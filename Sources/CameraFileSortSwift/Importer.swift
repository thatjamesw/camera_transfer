import AppKit
import Darwin
import Foundation

struct CameraScanner {
    static func detectCards(includePaths: [String]) -> [URL] {
        mountedRemovableVolumes().filter { url in
            for rel in includePaths {
                let candidate = url.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return true
                }
            }
            return false
        }
    }

    static func mountedRemovableVolumes() -> [URL] {
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(at: volumesURL, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                return false
            }
            return !shouldExcludeVolume(url)
        }
    }

    private static func shouldExcludeVolume(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.contains("macintosh hd") {
            return true
        }
        let keys: Set<URLResourceKey> = [
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        if values?.volumeIsInternal == true {
            return true
        }
        let removable = values?.volumeIsRemovable == true
        let ejectable = values?.volumeIsEjectable == true
        if !(removable || ejectable) {
            return true
        }
        return false
    }
}

private final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

struct Importer {
    let settings: AppSettings
    let importDate: Date
    private let formatter: Locked<DateFormatter>

    private let cancellation: Progress
    private let stageCopy: (URL, URL, @escaping (Int64) -> Void) throws -> Void
    private let capacity: (URL) throws -> DestinationCapacity

    init(settings: AppSettings, importDate: Date = Date(),
         cancellation: Progress = Progress(totalUnitCount: 1),
         stageCopy: @escaping (URL, URL, @escaping (Int64) -> Void) throws -> Void = { try Importer.copyWithProgress($0, to: $1, onBytes: $2) },
         capacity: @escaping (URL) throws -> DestinationCapacity = DestinationCapacity.read) {
        self.cancellation = cancellation
        self.capacity = capacity
        self.stageCopy = stageCopy
        self.settings = settings
        self.importDate = importDate
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = settings.importDateFormat
        self.formatter = Locked(formatter)
    }

    private static let sidecars: Set<String> = [
        ".aae", ".bim", ".cpi", ".dop", ".lrf", ".lrv", ".mpl", ".pp3",
        ".rpp", ".srt", ".thm", ".wav", ".xmp", ".xml"
    ]

    func mediaCounts(_ sources: [URL]) -> (photos: Int, videos: Int, errors: [String]) {
        let scans = scanSources(sources, countsOnly: true)
        return (scans.reduce(0) { $0 + $1.photoFiles.count },
                scans.reduce(0) { $0 + $1.videoFiles.count },
                scans.flatMap(\.errors))
    }

    func scanSources(_ sources: [URL]) -> [SourceScan] {
        scanSources(sources, countsOnly: false)
    }

    private func scanSources(_ sources: [URL], countsOnly: Bool) -> [SourceScan] {
        guard !cancellation.isCancelled else { return [] }
        let scanCount = sources.count
        guard scanCount > 0 else { return [] }

        let photos = Set(settings.photoExtensions.map(normalizedExtension))
        let videos = Set(settings.videoExtensions.map(normalizedExtension)).subtracting(photos)
        let companions = Self.sidecars.subtracting(photos).subtracting(videos)
        let includePhotos = shouldInclude(.photo)
        let includeVideos = shouldInclude(.video)
        let results = (0..<scanCount).map { _ in Locked<SourceScan?>(nil) }
        DispatchQueue.concurrentPerform(iterations: scanCount) { index in
            let source = sources[index]
            var scanErrors: [String] = []
            var photoFiles: [URL] = []
            var videoFiles: [URL] = []
            var companionFiles: [URL] = []
            enumerateFiles(in: source, countsOnly: countsOnly, errors: &scanErrors) { file in
                let ext = file.pathExtensionWithDot.lowercased()
                if includePhotos && photos.contains(ext) { photoFiles.append(file) }
                else if includeVideos && videos.contains(ext) { videoFiles.append(file) }
                else if !countsOnly && companions.contains(ext) { companionFiles.append(file) }
            }
            // Only transfers need stable ordering. Sidecars are sorted within their group.
            if !countsOnly && !cancellation.isCancelled {
                photoFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                videoFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            }
            let scan = SourceScan(
                source: source,
                photoFiles: photoFiles,
                videoFiles: videoFiles,
                errors: scanErrors,
                companionFiles: companionFiles
            )
            results[index].withLock { $0 = scan }
        }

        return deduplicatedScans(results.compactMap { $0.withLock { $0 } })
    }

    // Count sidecars and check for a prompt in one pass over the scanned cards.
    func importSummary(scans: [SourceScan]) -> (count: Int, needsPrompt: Bool) {
        let photoDir = destinationDir(type: .photo)
        let videoDir = destinationDir(type: .video)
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
                let path = destinationDir(type: entry.type, fileURL: entry.dateReferenceFile, fallback: entry.fallbackDir)
                    .appendingPathComponent(entry.file.lastPathComponent).path
                return !seen.insert(path.lowercased()).inserted ||
                    (try? FileManager.default.attributesOfItem(atPath: path)) != nil
            }
        }
        return (count, needsPrompt)
    }

    func runImport(scans: [SourceScan], onProgress: ((ProgressUpdate) -> Void)? = nil) -> TransferResult {
        guard !cancellation.isCancelled else { return TransferResult(cancelled: true) }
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
        do { try validatePaths(sources: scans.map(\.source)) } catch {
            result.failed = 1
            result.transferFailures = [error.localizedDescription]
            return result
        }
        let importScans = deduplicatedScans(scans)
        let photoDir = destinationDir(type: .photo)
        let videoDir = destinationDir(type: .video)
        let cardEntries = importScans.map { scan in
            buildTransferEntries(for: scan, photoDir: photoDir, videoDir: videoDir)
        }
        let totalFiles = cardEntries.reduce(0) { $0 + $1.count }
        guard !cancellation.isCancelled else { return TransferResult(cancelled: true) }
        if totalFiles == 0 {
            return result
        }

        let previousImports = previousImportCandidates(for: cardEntries)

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
        let importState = ImportState(totalBytes: cardEntries.joined().reduce(0) { $0 + Int64($1.size ?? 0) })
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

        result = importState.snapshotResult()

        result.cancelled = cancellation.isCancelled
        if settings.ejectAfter && result.failed == 0 && !result.cancelled {
            for target in ejectTargets(for: scans) {
                if cancellation.isCancelled { result.cancelled = true; break }
                if let failure = eject(target: target) {
                    result.ejectFailures.append("\(target.displayName): \(failure)")
                }
            }
        }

        return result
    }

    private func enumerateFiles(in source: URL, countsOnly: Bool, errors: inout [String], visit: (URL) -> Void) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue, FileManager.default.isReadableFile(atPath: source.path) else {
            errors.append("Cannot read source: " + source.path)
            return
        }
        var keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        if !countsOnly { keys.append(.fileSizeKey) }
        if !countsOnly && settings.dateSource == .fileDate { keys += [.creationDateKey, .contentModificationDateKey] }
        let failures = Locked<[String]>([])
        guard let enumerator = FileManager.default.enumerator(
            at: source.resolvingSymlinksInPath(),
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                failures.withLock { $0.append(url.path + ": " + error.localizedDescription) }
                return true
            }
        ) else {
            errors.append("Cannot enumerate source: " + source.path)
            return
        }

        for case let url as URL in enumerator {
            if cancellation.isCancelled { break }
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true {
                    visit(url)
                }
            } catch {
                errors.append(url.path + ": " + error.localizedDescription)
            }
        }
        errors.append(contentsOf: failures.withLock { $0 })
    }

    private func deduplicatedScans(_ scans: [SourceScan]) -> [SourceScan] {
        var seenFiles = Set<String>()
        return scans.compactMap { scan in
            let photoFiles = uniqueMediaFiles(scan.photoFiles, seenFiles: &seenFiles)
            let videoFiles = uniqueMediaFiles(scan.videoFiles, seenFiles: &seenFiles)
            guard !photoFiles.isEmpty || !videoFiles.isEmpty || !scan.errors.isEmpty else {
                return nil
            }
            return SourceScan(
                source: scan.source,
                photoFiles: photoFiles,
                videoFiles: videoFiles,
                errors: scan.errors,
                companionFiles: scan.companionFiles
            )
        }
    }

    private func uniqueMediaFiles(_ files: [URL], seenFiles: inout Set<String>) -> [URL] {
        files.filter { file in
            !cancellation.isCancelled && seenFiles.insert(mediaIdentity(for: file)).inserted
        }
    }

    private func mediaIdentity(for file: URL) -> String {
        var info = stat()
        let path = file.standardizedFileURL.path
        if stat(path, &info) == 0 {
            return "file:\(info.st_dev):\(info.st_ino)"
        }
        return "path:\(path)"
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
            func add(_ file: URL, reference: URL) {
                guard seen.insert(mediaIdentity(for: file)).inserted else { return }
                entries.append(TransferEntry(file: file, size: try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, dateReferenceFile: reference, fallbackDir: directory, type: type))
            }
            for file in files {
                if cancellation.isCancelled { break }
                add(file, reference: file)
                guard !companions.isEmpty, let siblings = companions[CompanionKey(file)] else { continue }
                for companion in siblings.sorted(by: { $0.path < $1.path }) {
                    add(companion, reference: file)
                }
            }
        }
        if shouldInclude(.photo) { append(scan.photoFiles, type: .photo, directory: photoDir) }
        if shouldInclude(.video) { append(scan.videoFiles, type: .video, directory: videoDir) }
        return entries
    }

    private func checkSpace(for cards: [[TransferEntry]], previousImports: [String: [URL]]) throws {
        var destinations: [URL: DestinationCapacity] = [:]
        // The first pass is an upper bound. Only pay for collision checks and
        // byte comparisons if the entire selection might not fit.
        for refine in [false, true] {
            var budget = ImportSpaceBudget()
            for entry in cards.joined() {
                if cancellation.isCancelled { throw CancellationError() }
                let directory = destinationDir(type: entry.type, fileURL: entry.dateReferenceFile, fallback: entry.fallbackDir)
                if destinations[directory] == nil {
                    do { destinations[directory] = try capacity(directory) }
                    catch { throw importError("Cannot check available space at \(directory.path). \(error.localizedDescription)") }
                }
                guard let disk = destinations[directory] else { throw CocoaError(.fileReadUnknown) }
                var skipTarget: URL?
                if refine {
                    let target = directory.appendingPathComponent(entry.file.lastPathComponent)
                    if settings.duplicatePolicy == .skip || settings.duplicatePolicy == .prompt {
                        if FileManager.default.fileExists(atPath: target.path) { continue }
                        skipTarget = target
                    }
                    if alreadyImported(entry.file, target: target, previousImports: previousImports) { continue }
                }
                guard let size = entry.size else {
                    throw importError("Cannot determine the size of " + entry.file.path)
                }
                budget.reserve(bytes: Int64(size), on: disk, skipTarget: skipTarget)
            }
            if cancellation.isCancelled { throw CancellationError() }
            guard let shortage = budget.shortfall else { return }
            if refine { throw shortage }
        }
    }

    private func alreadyImported(_ file: URL, target: URL, previousImports: [String: [URL]]) -> Bool {
        guard let candidates = previousImports[file.lastPathComponent.lowercased()],
              !FileManager.default.fileExists(atPath: target.path) else { return false }
        return candidates.contains {
            !cancellation.isCancelled && $0.deletingLastPathComponent() != target.deletingLastPathComponent()
                && identicalContents(file, $0)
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
        let keepBoth = settings.duplicatePolicy == .keepBoth ? keepBothTargets(for: entries) : ([:], 0)
        state.recordDuplicates(keepBoth.1)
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

                let actualDestDir = destinationDir(type: entry.type, fileURL: entry.dateReferenceFile, fallback: entry.fallbackDir)
                let proposedTarget = actualDestDir.appendingPathComponent(entry.file.lastPathComponent)
                // Same-day collisions still use the user's duplicate policy. A verified
                // copy in another date folder needs no additional import (or source deletion).
                if alreadyImported(entry.file, target: proposedTarget, previousImports: previousImports) {
                    state.recordPreviouslyImported()
                    let progress = state.markCompleted(cardName: cardName, fileName: entry.file.lastPathComponent, cardTotal: entries.count, totalFiles: totalFiles)
                    onProgress?(progress)
                    return
                }
                if cancellation.isCancelled { return }
                let target = keepBoth.0[entry.file] ?? proposedTarget
                let resolution = state.resolveDestination(
                    proposedTarget: target,
                    duplicatePolicy: settings.duplicatePolicy
                )

                switch resolution {
                case .skip:
                    let progress = state.markCompleted(cardName: cardName, fileName: entry.file.lastPathComponent, cardTotal: entries.count, totalFiles: totalFiles)
                    onProgress?(progress)
                case .transfer(let finalTarget):
                    let outcome = moveOrCopy(entry.file, to: finalTarget) { bytes in
                        state.updateCopiedBytes(bytes)
                        onProgress?(state.markStarted(cardName: cardName, fileName: entry.file.lastPathComponent,
                                                      cardTotal: entries.count, totalFiles: totalFiles))
                    }
                    if case .cancelled = outcome { return }
                    state.finishTransfer(
                        source: entry.file,
                        target: finalTarget,
                        outcome: outcome
                    )
                    let progress = state.markCompleted(cardName: cardName, fileName: entry.file.lastPathComponent, cardTotal: entries.count, totalFiles: totalFiles)
                    onProgress?(progress)
                }
            }
        }

    }

    private func previousImportCandidates(for cards: [[TransferEntry]]) -> [String: [URL]] {
        guard settings.dateSource == .importDate else { return [:] }
        let filenames = Set(cards.joined().lazy.map { $0.file.lastPathComponent.lowercased() })
        let fm = FileManager.default
        var candidates: [String: [URL]] = [:]
        let folders = Set([destinationFolderName(for: .photo), destinationFolderName(for: .video)])
        for folder in folders {
            let root = settings.targetRoot.appendingPathComponent(folder)
            guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                  let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in enumerator {
                if cancellation.isCancelled { return [:] }
                guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true, filenames.contains(file.lastPathComponent.lowercased()),
                      (try? validateOutput(file)) != nil else { continue }
                candidates[file.lastPathComponent.lowercased(), default: []].append(file)
            }
        }
        return candidates
    }

    private func identicalContents(_ source: URL, _ existing: URL) -> Bool {
        // Metadata narrows candidates; only a complete, bounded-memory byte comparison
        // proves a match. Missing, unreadable, or changing files are never skipped.
        let fm = FileManager.default
        do {
            try validateOutput(existing)
            let sourceAttributes = try fm.attributesOfItem(atPath: source.path)
            let existingAttributes = try fm.attributesOfItem(atPath: existing.path)
            guard sourceAttributes[.type] as? FileAttributeType == .typeRegular,
                  existingAttributes[.type] as? FileAttributeType == .typeRegular,
                  sourceAttributes[.size] as? NSNumber == existingAttributes[.size] as? NSNumber else { return false }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let previous = try FileHandle(forReadingFrom: existing)
            defer { try? previous.close() }
            while true {
                if cancellation.isCancelled { return false }
                // FileHandle's autoreleased buffers must not accumulate across a video.
                let (matches, finished) = try autoreleasepool {
                    let left = try input.read(upToCount: 1024 * 1024) ?? Data()
                    let right = try previous.read(upToCount: 1024 * 1024) ?? Data()
                    return (left == right, left.isEmpty)
                }
                guard matches else { return false }
                if finished { break }
            }
            for (file, before) in [(source, sourceAttributes), (existing, existingAttributes)] {
                let after = try fm.attributesOfItem(atPath: file.path)
                for key: FileAttributeKey in [.size, .modificationDate, .systemFileNumber, .systemNumber, .type] {
                    guard let old = before[key] as? NSObject, let new = after[key] as? NSObject,
                          old == new else { return false }
                }
            }
            return true
        } catch {
            return false
        }
    }

    private func keepBothTargets(for entries: [TransferEntry]) -> ([URL: URL], Int) {
        let groups = Dictionary(grouping: entries, by: { $0.dateReferenceFile.deletingPathExtension() })
        var seen = Set<URL>()
        var reserved = Set<String>()
        var targets: [URL: URL] = [:]
        var duplicateCount = 0
        // Use source order so the result is stable across imports.
        for entry in entries where seen.insert(entry.dateReferenceFile.deletingPathExtension()).inserted {
            let group = groups[entry.dateReferenceFile.deletingPathExtension()] ?? []
            var suffix = 0
            while true {
                if cancellation.isCancelled { return ([:], 0) }
                let candidates = group.map { member -> URL in
                    let directory = destinationDir(type: member.type, fileURL: member.dateReferenceFile, fallback: member.fallbackDir)
                    let base = member.file.deletingPathExtension().lastPathComponent
                    let name = suffix == 0 ? base : "\(base)_\(suffix)"
                    return directory.appendingPathComponent(name).appendingPathExtension(member.file.pathExtension)
                }
                let collisions = candidates.filter {
                    reserved.contains($0.path.lowercased()) ||
                    (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil
                }.count
                if suffix == 0 { duplicateCount += collisions }
                if collisions == 0 {
                    for (member, target) in zip(group, candidates) {
                        targets[member.file] = target
                        reserved.insert(target.path.lowercased())
                    }
                    break
                }
                suffix += 1
            }
        }
        return (targets, duplicateCount)
    }

    private func moveOrCopy(_ file: URL, to target: URL, onBytes: @escaping (Int64) -> Void) -> TransferOutcome {
        do {
            try validateOutput(target)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return .failure(error.localizedDescription) }
        let writingOptions: NSFileCoordinator.WritingOptions =
            FileManager.default.fileExists(atPath: target.path) ? .forReplacing : []
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var outcome: TransferOutcome = .failure("File coordination did not complete.")
        if settings.action == .move {
            coordinator.coordinate(writingItemAt: file, options: .forDeleting,
                                   writingItemAt: target, options: writingOptions,
                                   error: &coordinationError) { source, destination in
                outcome = transferCoordinated(source, to: destination, onBytes: onBytes)
            }
        } else {
            coordinator.coordinate(readingItemAt: file, options: [],
                                   writingItemAt: target, options: writingOptions,
                                   error: &coordinationError) { source, destination in
                outcome = transferCoordinated(source, to: destination, onBytes: onBytes)
            }
        }
        return coordinationError.map { .failure($0.localizedDescription) } ?? outcome
    }

    private func transferCoordinated(_ file: URL, to target: URL, onBytes: @escaping (Int64) -> Void) -> TransferOutcome {
        let fm = FileManager.default
        let staging = target.deletingLastPathComponent().appendingPathComponent(".camera-transfer-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        do {
            try validateOutput(target)
            let source = file.resolvingSymlinksInPath().standardizedFileURL
            guard source != target.resolvingSymlinksInPath().standardizedFileURL else {
                throw importError("Source and destination refer to the same file.")
            }
            let attributes = try fm.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw importError("Source is no longer a regular file.")
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if cancellation.isCancelled { return .cancelled }
            try stageCopy(file, staging, onBytes)
            let copiedAttributes = try fm.attributesOfItem(atPath: staging.path)
            let currentAttributes = try fm.attributesOfItem(atPath: file.path)
            guard attributes[.size] as? NSNumber == copiedAttributes[.size] as? NSNumber,
                  attributes[.size] as? NSNumber == currentAttributes[.size] as? NSNumber,
                  attributes[.modificationDate] as? Date == currentAttributes[.modificationDate] as? Date else {
                throw importError("Source changed during transfer. Original retained.")
            }
            // Commit on the destination filesystem; non-overwrite must never replace a late arrival.
            try validateOutput(target)
            // Once commit begins, finish it and the move cleanup as one unit.
            if cancellation.isCancelled { return .cancelled }
            if settings.duplicatePolicy == .overwrite && fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: staging, options: [.usingNewMetadataOnly])
            } else {
                try fm.moveItem(at: staging, to: target)
            }
            if settings.action == .move { try fm.removeItem(at: file) }
            return .success
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    static func copyWithProgress(_ source: URL, to destination: URL, allowClone: Bool = true,
                                 onBytes: @escaping (Int64) -> Void) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }
        let observer = CopyProgressObserver(onBytes)
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            if stage == COPYFILE_ERR { return COPYFILE_QUIT }
            guard what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS,
                  let state, let context else { return COPYFILE_CONTINUE }
            var bytes: off_t = 0
            if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &bytes) == 0 {
                Unmanaged<CopyProgressObserver>.fromOpaque(context).takeUnretainedValue().update(Int64(bytes))
            }
            return COPYFILE_CONTINUE
        }
        let context = Unmanaged.passUnretained(observer).toOpaque()
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self)) == 0,
              copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        onBytes(0)
        let status = withExtendedLifetime(observer) {
            source.withUnsafeFileSystemRepresentation { sourcePath in
                destination.withUnsafeFileSystemRepresentation { destinationPath in
                    copyfile(sourcePath, destinationPath, state, copyfile_flags_t(COPYFILE_ALL | (allowClone ? COPYFILE_CLONE : 0) | COPYFILE_EXCL | COPYFILE_NOFOLLOW))
                }
            }
        }
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // A successful APFS clone has no data callbacks but completes the logical bytes.
        onBytes(fileSize(destination))
    }

    private func importError(_ message: String) -> NSError {
        NSError(domain: "CameraFileSortSwift.Import", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func validatePaths(sources: [URL]) throws {
        let target = settings.targetRoot.resolvingSymlinksInPath().standardizedFileURL.path
        for sourceURL in sources {
            let source = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
            if source == "/" || target == source || target.hasPrefix(source + "/") || source.hasPrefix(target + "/") {
                throw importError("Source and destination folders must not overlap.")
            }
        }
        try validateOutput(settings.targetRoot.appendingPathComponent("placeholder"))
    }

    private func validateOutput(_ target: URL) throws {
        let configured = URL(fileURLWithPath: (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath)
        let components = configured.pathComponents
        if components.count > 2, components[1] == "Volumes",
           !FileManager.default.fileExists(atPath: "/Volumes/" + components[2]) {
            throw importError("Destination volume is not mounted.")
        }
        let base = configured
            .resolvingSymlinksInPath().standardizedFileURL
        let lexicalRoot = base.appendingPathComponent(settings.selectedDevice.folderName).standardizedFileURL
        let actualRoot = lexicalRoot.resolvingSymlinksInPath().standardizedFileURL
        guard actualRoot == lexicalRoot else { throw importError("The device folder must not be a symbolic link.") }
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.hasPrefix(actualRoot.path + "/") else {
            throw importError("Destination leaves the selected device folder.")
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
           attributes[.type] as? FileAttributeType != .typeRegular {
            throw importError("Destination is not a regular file.")
        }
    }

    private func mountedVolumeRoot(for source: URL) -> URL? {
        let standardizedPath = source.standardizedFileURL.path
        let components = NSString(string: standardizedPath).pathComponents
        guard components.count >= 3, components[0] == "/", components[1] == "Volumes" else {
            return nil
        }
        let volumePath = NSString.path(withComponents: Array(components.prefix(3)))
        return URL(fileURLWithPath: volumePath, isDirectory: true)
    }

    private func destinationDir(type: MediaType) -> URL {
        return destinationDir(type: type, fileURL: nil)
    }

    private func destinationDir(type: MediaType, fileURL: URL?, fallback: URL? = nil) -> URL {
        // The per-type directory already includes the import date, if enabled.
        if settings.dateSource != .fileDate, let fallback { return fallback }
        let root = settings.targetRoot
        let folderName = destinationFolderName(for: type)
        if settings.dateSource == .none {
            return root.appendingPathComponent(folderName)
        }
        let dateString = dateStringFor(fileURL: fileURL)
        if let dateString {
            return root.appendingPathComponent(folderName).appendingPathComponent(dateString)
        }
        if let fallback {
            return fallback
        }
        let date = formatter.withLock { $0.string(from: importDate) }
        return root.appendingPathComponent(folderName).appendingPathComponent(date)
    }

    private func dateStringFor(fileURL: URL?) -> String? {
        switch settings.dateSource {
        case .importDate:
            return formatter.withLock { $0.string(from: importDate) }
        case .fileDate:
            guard let fileURL else { return nil }
            let values = try? fileURL.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            guard let date = values?.creationDate ?? values?.contentModificationDate else { return nil }
            return formatter.withLock { $0.string(from: date) }
        case .none:
            return nil
        }
    }

    private func normalizedExtension(_ ext: String) -> String {
        let trimmed = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix(".") ? trimmed : ".\(trimmed)"
    }

    private func shouldInclude(_ type: MediaType) -> Bool {
        switch settings.mediaSelection {
        case .photo:
            return type == .photo
        case .video:
            return type == .video
        case .both:
            return type == .photo || type == .video
        }
    }

    private func destinationFolderName(for type: MediaType) -> String {
        switch settings.destinationMode {
        case .separate:
            return type.rawValue
        case .same:
            return settings.sameFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "media"
                : settings.sameFolderName
        case .custom:
            if type == .photo {
                return settings.photoFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "photo"
                    : settings.photoFolderName
            }
            return settings.videoFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "video"
                : settings.videoFolderName
        }
    }

    private func ensureVolumeIsEjectable(_ volume: URL) throws {
        let values = try volume.resourceValues(forKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey])
        if values.volumeIsInternal == true {
            throw NSError(domain: "CameraFileSortSwift.Eject", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This volume is internal and cannot be ejected."
            ])
        }
        let canEject = values.volumeIsRemovable == true || values.volumeIsEjectable == true
        if !canEject {
            throw NSError(domain: "CameraFileSortSwift.Eject", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "This volume cannot be safely ejected."
            ])
        }
    }

    private func ejectTargets(for scans: [SourceScan]) -> [EjectTarget] {
        let selectedVolumes = scans.compactMap { mountedVolumeRoot(for: $0.source) }
        guard !selectedVolumes.isEmpty else { return [] }

        let mountedVolumes = CameraScanner.mountedRemovableVolumes()
        var groupedVolumes: [String: [URL]] = [:]
        var metadataByPath: [String: DiskMetadata] = [:]
        for volume in mountedVolumes {
            guard let metadata = diskMetadata(for: volume) else { continue }
            metadataByPath[volume.path] = metadata
            groupedVolumes[metadata.wholeDiskIdentifier, default: []].append(volume)
        }

        let selectedMetadata = selectedVolumes.compactMap { metadataByPath[$0.path] ?? diskMetadata(for: $0) }
        let selectedGroupingKeys = Set(selectedMetadata.flatMap(\.cameraGroupingKeys))
        let selectedWholeDisks = Set(selectedMetadata.map(\.wholeDiskIdentifier))
        let companionVolumes = mountedVolumes.filter { volume in
            guard !selectedVolumes.contains(where: { $0.path == volume.path }) else { return false }
            guard looksLikeCameraCompanionVolume(volume) else { return false }
            guard let metadata = metadataByPath[volume.path] else { return false }
            if selectedWholeDisks.contains(metadata.wholeDiskIdentifier) {
                return true
            }
            return !selectedGroupingKeys.isDisjoint(with: metadata.cameraGroupingKeys)
        }
        let volumesToEject = selectedVolumes + companionVolumes

        var seenIdentifiers = Set<String>()
        var targets: [EjectTarget] = []
        for volume in volumesToEject {
            if let metadata = metadataByPath[volume.path] ?? diskMetadata(for: volume) {
                guard seenIdentifiers.insert(metadata.wholeDiskIdentifier).inserted else { continue }
                let siblingVolumes = groupedVolumes[metadata.wholeDiskIdentifier] ?? [volume]
                targets.append(.wholeDisk(identifier: metadata.wholeDiskIdentifier, volumes: siblingVolumes.sorted { $0.path < $1.path }))
                continue
            }

            guard seenIdentifiers.insert(volume.path).inserted else { continue }
            targets.append(.volume(volume))
        }

        return targets
    }

    private func looksLikeCameraCompanionVolume(_ volume: URL) -> Bool {
        if volume.lastPathComponent.caseInsensitiveCompare("PMHOME") == .orderedSame {
            return true
        }
        for rel in settings.includePaths {
            if FileManager.default.fileExists(atPath: volume.appendingPathComponent(rel).path) {
                return true
            }
        }
        return false
    }

    private func eject(target: EjectTarget) -> String? {
        switch target {
        case .wholeDisk(let identifier, let volumes):
            guard volumes.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                return nil
            }
            do {
                for volume in volumes {
                    try ensureVolumeIsEjectable(volume)
                    let output = settings.targetRoot.resolvingSymlinksInPath().path
                    if output == volume.path || output.hasPrefix(volume.path + "/") {
                        throw importError("The destination is on this device; left mounted.")
                    }
                }
                try ejectWholeDisk(identifier)
                return nil
            } catch {
                return error.localizedDescription
            }
        case .volume(let volume):
            guard FileManager.default.fileExists(atPath: volume.path) else { return nil }
            do {
                try ensureVolumeIsEjectable(volume)
                let output = settings.targetRoot.resolvingSymlinksInPath().path
                guard !output.hasPrefix(volume.path + "/") else { throw importError("The destination is on this device; left mounted.") }
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    private func diskMetadata(for volume: URL) -> DiskMetadata? {
        guard let info = diskInfo(for: volume) else {
            return nil
        }
        guard let wholeDiskIdentifier = wholeDiskIdentifier(from: info) else {
            return nil
        }
        return DiskMetadata(
            wholeDiskIdentifier: wholeDiskIdentifier,
            cameraGroupingKeys: cameraGroupingKeys(from: info)
        )
    }

    private func wholeDiskIdentifier(from info: [String: Any]) -> String? {
        if let wholeDisk = info["ParentWholeDisk"] as? String, !wholeDisk.isEmpty {
            return wholeDisk
        }
        if let wholeDisk = info["PartOfWhole"] as? String, !wholeDisk.isEmpty {
            return wholeDisk
        }
        if info["WholeDisk"] as? Bool == true, let deviceIdentifier = info["DeviceIdentifier"] as? String, !deviceIdentifier.isEmpty {
            return deviceIdentifier
        }
        return nil
    }

    private func cameraGroupingKeys(from info: [String: Any]) -> Set<String> {
        let keyNames = ["DeviceTreePath"]
        return Set(keyNames.compactMap { key in
            guard let value = info[key] else { return nil }
            if let stringValue = value as? String, !stringValue.isEmpty {
                return "\(key)=\(stringValue)"
            }
            if let boolValue = value as? Bool {
                return "\(key)=\(boolValue)"
            }
            return nil
        })
    }

    private func diskInfo(for volume: URL) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["info", "-plist", volume.path]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        let outputData: Data
        do {
            try process.run()
            outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        guard let plist = try? PropertyListSerialization.propertyList(from: outputData, options: [], format: nil),
              let info = plist as? [String: Any] else {
            return nil
        }
        return info
    }

    private func ejectWholeDisk(_ identifier: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["eject", identifier]

        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }

        try process.run()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "CameraFileSortSwift.Eject", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "diskutil failed to eject the device."
            ])
        }
    }
}

private enum EjectTarget {
    case wholeDisk(identifier: String, volumes: [URL])
    case volume(URL)

    var displayName: String {
        switch self {
        case .wholeDisk(_, let volumes):
            let names = volumes.map(\.lastPathComponent).sorted()
            return names.joined(separator: ", ")
        case .volume(let volume):
            return volume.lastPathComponent
        }
    }
}

private struct DiskMetadata {
    let wholeDiskIdentifier: String
    let cameraGroupingKeys: Set<String>
}

struct SourceScan {
    let source: URL
    let photoFiles: [URL]
    let videoFiles: [URL]
    var errors: [String] = []
    let companionFiles: [URL]
}

struct ProgressUpdate {
    let currentCard: String
    let currentFile: String
    let cardProgress: Double
    let overallProgress: Double
    let overallIndex: Int
    let transfer: TransferProgress
}

struct TransferProgress {
    var copiedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var remainingBytes: Int64 = 0
    var elapsed: TimeInterval = 0
    var isCopying = false

    var bytesPerSecond: Double? {
        guard elapsed >= 1, copiedBytes > 0 else { return nil }
        return Double(copiedBytes) / elapsed
    }

    var estimatedSecondsRemaining: TimeInterval? {
        guard remainingBytes > 0, let rate = bytesPerSecond else { return nil }
        return Double(remainingBytes) / rate
    }

    var bytesText: String {
        let copied = ByteCountFormatter.string(fromByteCount: copiedBytes, countStyle: .decimal)
        let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .decimal)
        return "\(copied) of \(total) transferred"
    }

    var speedText: String {
        guard let rate = bytesPerSecond else { return "Measuring speed…" }
        return String(format: "%.1f MB/s", rate / 1_000_000)
    }

    var remainingText: String {
        if totalBytes > 0 && remainingBytes == 0 { return "Finishing…" }
        guard let seconds = estimatedSecondsRemaining else { return isCopying ? "Estimating time…" : "Checking files…" }
        let minutes = Int(ceil(min(seconds, Double(Int.max / 2)) / 60))
        if seconds < 60 { return "About \(Int(ceil(seconds))) sec remaining" }
        if minutes < 60 { return "About \(minutes) min remaining" }
        return "About \(minutes / 60) hr \(minutes % 60) min remaining"
    }
}

private final class CopyProgressObserver {
    let update: (Int64) -> Void
    init(_ update: @escaping (Int64) -> Void) { self.update = update }
}

private func fileSize(_ file: URL) -> Int64 {
    (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
}

enum MediaType: String {
    case photo
    case video
}

private extension URL {
    var pathExtensionWithDot: String {
        let ext = pathExtension
        if ext.isEmpty { return "" }
        return ".\(ext)"
    }
}

private struct TransferEntry {
    let file: URL
    let size: Int?
    let dateReferenceFile: URL
    let fallbackDir: URL
    let type: MediaType
}

private enum DestinationResolution {
    case skip
    case transfer(URL)
}

private enum TransferOutcome {
    case cancelled
    case success
    case failure(String)
}

// Transfers are deliberately serial: bounded memory and predictable writes to camera cards.
private final class ImportState {
    private var result = TransferResult()
    private var overallCompleted = 0
    private let totalBytes: Int64
    private var handledBytes: Int64 = 0
    private var copiedBytes: Int64 = 0
    private var currentBytes: Int64 = 0
    private var currentSize: Int64 = 0
    private var isCopying = false
    private var startedAt: TimeInterval?

    init(totalBytes: Int64) { self.totalBytes = totalBytes }

    func beginFile(size: Int64) {
        currentSize = size
        currentBytes = 0
        isCopying = false
    }

    func updateCopiedBytes(_ bytes: Int64) {
        if startedAt == nil { startedAt = ProcessInfo.processInfo.systemUptime }
        isCopying = true
        currentBytes = max(currentBytes, max(0, min(bytes, currentSize)))
    }

    private var cardCompleted: [String: Int] = [:]

    func resolveDestination(proposedTarget: URL, duplicatePolicy: DuplicatePolicy) -> DestinationResolution {
        let attributes = try? FileManager.default.attributesOfItem(atPath: proposedTarget.path)
        guard attributes != nil else { return .transfer(proposedTarget) }
        result.duplicates += 1
        switch duplicatePolicy {
        case .skip, .prompt:
            result.skipped += 1
            return .skip
        case .keepBoth:
            return .transfer(uniqueDestination(for: proposedTarget))
        case .overwrite:
            return .transfer(proposedTarget)
        }
    }

    func finishTransfer(source: URL, target: URL, outcome: TransferOutcome) {
        switch outcome {
        case .cancelled: return
        case .success:
            result.copied += 1
        case .failure(let message):
            result.failed += 1
            result.transferFailures.append("\(source.path) -> \(target.path): \(message)")
        }
    }

    func recordDuplicates(_ count: Int) { result.duplicates += count }

    func recordPreviouslyImported() {
        result.duplicates += 1
        result.skipped += 1
    }

    func beginCard(_ name: String) { cardCompleted[name] = 0 }

    func markStarted(cardName: String, fileName: String, cardTotal: Int, totalFiles: Int) -> ProgressUpdate {
        // Leave room for validation and committing the staged file.
        let fraction = currentSize > 0 ? min(0.99, Double(currentBytes) / Double(currentSize)) : 0
        return ProgressUpdate(
            currentCard: cardName, currentFile: fileName,
            cardProgress: min(1, progressValue(index: cardCompleted[cardName, default: 0], total: cardTotal) + fraction / Double(max(1, cardTotal))),
            overallProgress: min(1, progressValue(index: overallCompleted, total: totalFiles) + fraction / Double(max(1, totalFiles))),
            overallIndex: overallCompleted,
            transfer: TransferProgress(
                copiedBytes: copiedBytes + currentBytes,
                totalBytes: totalBytes - handledBytes + copiedBytes,
                remainingBytes: max(0, totalBytes - handledBytes - currentBytes),
                elapsed: startedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0,
                isCopying: isCopying
            )
        )
    }

    func markCompleted(cardName: String, fileName: String, cardTotal: Int, totalFiles: Int) -> ProgressUpdate {
        copiedBytes += currentBytes
        handledBytes += currentSize
        currentBytes = 0
        isCopying = false
        overallCompleted += 1
        cardCompleted[cardName, default: 0] += 1
        return markStarted(cardName: cardName, fileName: fileName, cardTotal: cardTotal, totalFiles: totalFiles)
    }

    func snapshotResult() -> TransferResult { result }

    private func uniqueDestination(for target: URL) -> URL {
        let base = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension
        var counter = 1
        while true {
            let candidate = target.deletingLastPathComponent()
                .appendingPathComponent("\(base)_\(counter)")
                .appendingPathExtension(ext)
            if (try? FileManager.default.attributesOfItem(atPath: candidate.path)) == nil {
                return candidate
            }
            counter += 1
        }
    }
}

private func progressValue(index: Int, total: Int) -> Double {
    guard total > 0 else { return 0 }
    return Double(index) / Double(total)
}
