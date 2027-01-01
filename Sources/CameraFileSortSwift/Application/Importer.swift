import Foundation

struct Importer {
    let settings: AppSettings
    let importDate: Date
    private let planner: DestinationPlanner

    private let files: ImportFileQueries
    private let volumes: VolumeManager
    private let cancellation: Progress
    private let stageCopy: (URL, URL, @escaping (Int64) -> Void) throws -> Void
    private let capacity: (URL) throws -> DestinationCapacity

    init(settings: AppSettings, importDate: Date = Date(),
         cancellation: Progress = Progress(totalUnitCount: 1),
         stageCopy: @escaping (URL, URL, @escaping (Int64) -> Void) throws -> Void = { try FileTransfer.copyWithProgress($0, to: $1, onBytes: $2) },
         capacity: @escaping (URL) throws -> DestinationCapacity = DestinationCapacity.read,
         files: ImportFileQueries = ImportFileQueries(),
         volumeSystem: any VolumeSystem = MacVolumeSystem()) {
        self.files = files
        self.volumes = VolumeManager(settings: settings, cancellation: cancellation, system: volumeSystem)
        self.cancellation = cancellation
        self.capacity = capacity
        self.stageCopy = stageCopy
        self.settings = settings
        self.importDate = importDate
        self.planner = DestinationPlanner(settings: settings, importDate: importDate)
    }

    private var scanner: MediaScanner {
        MediaScanner(settings: settings, cancellation: cancellation)
    }

    private var duplicates: DuplicateDetector {
        DuplicateDetector(settings: settings, cancellation: cancellation, planner: planner, files: files)
    }

    func mediaCounts(_ sources: [URL]) -> (photos: Int, videos: Int, errors: [String]) {
        scanner.mediaCounts(sources)
    }

    func scanSources(_ sources: [URL]) -> [SourceScan] {
        scanner.scanSources(sources)
    }

    // Count sidecars and check for a prompt in one pass over the scanned cards.
    func importSummary(scans: [SourceScan]) -> (count: Int, needsPrompt: Bool) {
        let photoDir = planner.destinationDir(type: .photo)
        let videoDir = planner.destinationDir(type: .video)
        var seen = Set<String>()
        var count = 0
        var needsPrompt = false
        for scan in scans {
            if cancellation.isCancelled { break }
            let entries = buildTransferEntries(for: scan, photoDir: photoDir, videoDir: videoDir)
            count += entries.count
            guard settings.duplicatePolicy == .prompt, !needsPrompt else { continue }
            needsPrompt = entries.contains { entry in
                if cancellation.isCancelled { return true }
                let target = entry.directory
                    .appendingPathComponent(entry.file.lastPathComponent)
                return !seen.insert(target.path.lowercased()).inserted || files.entryExists(target)
            }
        }
        return (count, needsPrompt)
    }

    private func validationFailure(_ scans: [SourceScan]) -> TransferResult? {
        var result = TransferResult()
        if let error = settings.destinationConfigurationError {
            result.failed = 1
            result.transferFailures = [error]
            return result
        }
        let scanErrors = scans.flatMap(\.errors)
        if !scanErrors.isEmpty {
            result.failed = scanErrors.count
            result.transferFailures = scanErrors
            return result
        }
        do { try DestinationValidator(settings: settings).validatePaths(sources: scans.map(\.source)) } catch {
            result.failed = 1
            result.transferFailures = [error.localizedDescription]
            return result
        }
        return nil
    }

    func runImport(scans: [SourceScan], onProgress: ((ProgressUpdate) -> Void)? = nil) -> TransferResult {
        guard !cancellation.isCancelled else { return TransferResult(cancelled: true) }
        if let failure = validationFailure(scans) { return failure }
        let importScans = scanner.deduplicatedScans(scans)
        let photoDir = planner.destinationDir(type: .photo)
        let videoDir = planner.destinationDir(type: .video)
        let cardEntries = importScans.map { scan in
            buildTransferEntries(for: scan, photoDir: photoDir, videoDir: videoDir)
        }
        let totalFiles = cardEntries.reduce(0) { $0 + $1.count }
        guard !cancellation.isCancelled else { return TransferResult(cancelled: true) }
        if totalFiles == 0 {
            return TransferResult()
        }

        let previousImports = duplicates.previousImportCandidates(for: cardEntries)

        do {
            try checkSpace(for: cardEntries, previousImports: previousImports)
        } catch is CancellationError {
            return TransferResult(cancelled: true)
        } catch let error as SpaceShortfall {
            return TransferResult(preflightError: error.localizedDescription)
        } catch {
            return TransferResult(failed: 1, transferFailures: [error.localizedDescription],
                                  preflightError: "Could not verify the transfer size or destination.")
        }

        // Preflight has verified that every entry has a size.
        let importState = ImportState(totalBytes: cardEntries.joined().reduce(0) { $0 + Int64($1.size ?? 0) },
                                      entryExists: files.entryExists)
        for (scan, cardFiles) in zip(importScans, cardEntries) {
            if cancellation.isCancelled { break }
            let cardName = scan.source.lastPathComponent
            processEntries(
                cardFiles,
                cardName: cardName,
                totalFiles: totalFiles,
                previousImports: previousImports,
                state: importState,
                onProgress: onProgress
            )
        }

        var result = importState.snapshotResult()

        result.cancelled = cancellation.isCancelled
        if settings.ejectAfter && result.failed == 0 && !result.cancelled {
            volumes.ejectSources(scans, result: &result)
        }

        return result
    }

    private struct CompanionKey: Hashable {
        let directory: URL
        let stem: String

        init(_ file: URL) {
            directory = file.deletingLastPathComponent()
            stem = file.deletingPathExtension().lastPathComponent.lowercased()
        }
    }

    private func buildTransferEntries(for scan: SourceScan, photoDir: URL, videoDir: URL) -> [TransferEntry] {
        // Share one index across photos and videos. RAW/JPEG pairs can share a sidecar.
        let companions = Dictionary(grouping: scan.companionFiles, by: CompanionKey.init)
        var entries: [TransferEntry] = []
        var seen = Set<String>()
        func append(_ files: [URL], type: MediaType, directory: URL) {
            func add(_ file: URL, reference: URL, destination: URL) {
                guard seen.insert(scanner.mediaIdentity(for: file)).inserted else { return }
                let size = self.files.size(file)
                entries.append(TransferEntry(file: file, size: size, dateReferenceFile: reference, directory: destination))
            }
            for file in files {
                if cancellation.isCancelled { break }
                // Resolve once so preflight, duplicate handling and writes use the same directory.
                let destination = settings.dateSource == .fileDate
                    ? planner.destinationDir(type: type, fileDate: scanner.fileDate(for: file))
                    : directory
                add(file, reference: file, destination: destination)
                guard !companions.isEmpty, let siblings = companions[CompanionKey(file)] else { continue }
                for companion in siblings.sorted(by: { $0.path < $1.path }) {
                    add(companion, reference: file, destination: destination)
                }
            }
        }
        if scanner.shouldInclude(.photo) { append(scan.photoFiles, type: .photo, directory: photoDir) }
        if scanner.shouldInclude(.video) { append(scan.videoFiles, type: .video, directory: videoDir) }
        return entries
    }

    private func reserve(_ entry: TransferEntry, directory: URL, disk: DestinationCapacity,
                         previousImports: [String: [URL]], refine: Bool, budget: inout ImportSpaceBudget) throws {
        var skipTarget: URL?
        if refine {
            let target = directory.appendingPathComponent(entry.file.lastPathComponent)
            if settings.duplicatePolicy == .skip || settings.duplicatePolicy == .prompt {
                if files.fileExists(target) { return }
                skipTarget = target
            }
            if duplicates.alreadyImported(entry.file, target: target, previousImports: previousImports) { return }
        }
        guard let size = entry.size else {
            throw importError("Cannot determine the size of " + entry.file.path)
        }
        budget.reserve(bytes: Int64(size), on: disk, skipTarget: skipTarget)
    }

    private func checkSpace(for cards: [[TransferEntry]], previousImports: [String: [URL]]) throws {
        var destinations: [URL: DestinationCapacity] = [:]
        // The first pass is an upper bound. Only pay for collision checks and
        // byte comparisons if the entire selection might not fit.
        for refine in [false, true] {
            var budget = ImportSpaceBudget()
            for entry in cards.joined() {
                if cancellation.isCancelled { throw CancellationError() }
                let directory = entry.directory
                if destinations[directory] == nil {
                    do { destinations[directory] = try capacity(directory) }
                    catch { throw importError("Cannot check available space at \(directory.path). \(error.localizedDescription)") }
                }
                guard let disk = destinations[directory] else { throw CocoaError(.fileReadUnknown) }
                try reserve(entry, directory: directory, disk: disk, previousImports: previousImports,
                            refine: refine, budget: &budget)
            }
            if cancellation.isCancelled { throw CancellationError() }
            guard let shortage = budget.shortfall else { return }
            if refine { throw shortage }
        }
    }

    private func processEntries(
        _ entries: [TransferEntry],
        cardName: String,
        totalFiles: Int,
        previousImports: [String: [URL]],
        state: ImportState,
        onProgress: ((ProgressUpdate) -> Void)?
    ) {
        guard !entries.isEmpty else { return }

        state.beginCard(cardName)
        let keepBoth = settings.duplicatePolicy == .keepBoth ? duplicates.keepBothTargets(for: entries) : ([:], 0)
        state.recordDuplicates(keepBoth.1)
        let transfer = FileTransfer(settings: settings, cancellation: cancellation, stageCopy: stageCopy)
        for entry in entries {
            if cancellation.isCancelled { break }
            autoreleasepool {
                state.beginFile(size: Int64(entry.size ?? 0))
                let startedProgress = state.markStarted(
                    cardName: cardName,
                    fileName: entry.file.lastPathComponent,
                    cardTotal: entries.count,
                    totalFiles: totalFiles
                )
                onProgress?(startedProgress)
                if cancellation.isCancelled { return }

                let actualDestDir = entry.directory
                let proposedTarget = actualDestDir.appendingPathComponent(entry.file.lastPathComponent)
                // Same-day collisions still use the user's duplicate policy. A verified
                // copy in another date folder needs no additional import (or source deletion).
                if duplicates.alreadyImported(entry.file, target: proposedTarget, previousImports: previousImports) {
                    state.recordPreviouslyImported()
                    let progress = state.markCompleted(cardName: cardName, fileName: entry.file.lastPathComponent, cardTotal: entries.count, totalFiles: totalFiles)
                    onProgress?(progress)
                    return
                }
                if cancellation.isCancelled { return }
                let target = keepBoth.0[entry.file] ?? proposedTarget
                let resolution = state.resolveDestination(proposedTarget: target, duplicatePolicy: settings.duplicatePolicy)
                if case .transfer(let finalTarget) = resolution {
                    let outcome = transfer.moveOrCopy(entry.file, to: finalTarget) { bytes in
                        state.updateCopiedBytes(bytes)
                        onProgress?(state.markStarted(cardName: cardName, fileName: entry.file.lastPathComponent,
                                                      cardTotal: entries.count, totalFiles: totalFiles))
                    }
                    if case .cancelled = outcome { return }
                    state.finishTransfer(source: entry.file, target: finalTarget, outcome: outcome)
                }
                let progress = state.markCompleted(cardName: cardName, fileName: entry.file.lastPathComponent,
                                                   cardTotal: entries.count, totalFiles: totalFiles)
                onProgress?(progress)
            }
        }

    }

}
