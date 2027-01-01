import ImageIO
import Foundation

@main
struct RegressionChecks {
    static func checkDetection(_ root: URL) throws {
        var settings = AppSettings.default
        let card = root.appendingPathComponent("UNTITLED")
        let folder = card.appendingPathComponent("DCIM/100MSDCF")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("DSC001.JPG")
        let output = CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil)!
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let metadata = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "ILCE-1M2"]]
        CGImageDestinationAddImage(output, context.makeImage()!, metadata as CFDictionary)
        precondition(CGImageDestinationFinalize(output))
        let sony = CameraIdentity.read(card, settings: settings)
        let sonyID = ImportTarget.sonyA1II.rawValue
        precondition(sony.match(in: settings) == sonyID)
        precondition(settings.renameDevice(sonyID, to: "Main camera") == nil)
        precondition(sony.match(in: settings) == sonyID)
        for (model, target) in [("FC8485", ImportTarget.djiAvata2), ("DJI FC9313", .djiMini5Pro),
                                ("Osmo Pocket 4 Pro", .djiPocket4Pro)] {
            precondition(CameraIdentity(volumeID: nil, models: [model]).match(in: settings) == target.rawValue)
        }
        let other = root.appendingPathComponent("other")
        let generic = CameraIdentity(volumeID: "card2", models: ["DJI", "NO NAME"])
        precondition(generic.match(in: settings) == nil)
        // The second slot reports a generic disk model and no photos. Both
        // USB product names must resolve even with a different saved profile.
        settings.activeDeviceID = ImportTarget.djiMini5Pro.rawValue
        let usb = CameraIdentity(volumeID: "slot2", models: ["ILCE-1M2"])
        let slots = [card: sony, other: usb]
        precondition(CameraIdentity.selection(for: [card, other], identities: slots, settings: settings) == sonyID)
        let drone = CameraIdentity(volumeID: nil, models: ["DJI Mini 5 Pro"])
        precondition(CameraIdentity.selection(for: [card, other], identities: [card: sony, other: drone], settings: settings) == nil)
        let cards = [card: sony, other: generic]
        func selection() -> String? {
            CameraIdentity.selection(for: [card, other], identities: cards, settings: settings)
        }
        precondition(selection() == nil)
        settings.cardDevices = ["card2": sonyID]
        precondition(selection() == sonyID)
        settings.cardDevices = ["card2": ImportTarget.djiAvata2.rawValue]
        precondition(selection() == nil)
        settings.removeDevice(sonyID)
        precondition(sony.match(in: settings) == nil)
    }

    static func checkSpaceAndCancellation(root: URL, settings: AppSettings) throws {
        let fm = FileManager.default
        var config = settings
        config.destinationRoot = root.appendingPathComponent("space-output").path
        config.action = .move
        let source = root.appendingPathComponent("space-card")
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let first = source.appendingPathComponent("A.JPG")
        let second = source.appendingPathComponent("B.MP4")
        let sidecar = source.appendingPathComponent("A.XMP")
        for url in [first, second, sidecar] { try Data("1234".utf8).write(to: url) }
        func space(_ bytes: Int64) -> (URL) -> DestinationCapacity {
            { _ in DestinationCapacity(volume: root, available: bytes, caseSensitive: true) }
        }
        var budget = ImportSpaceBudget()
        budget.reserve(bytes: 8, on: space(8)(root), skipTarget: first)
        budget.reserve(bytes: 8, on: space(8)(root), skipTarget: first)
        let external = DestinationCapacity(volume: source, available: 5, caseSensitive: true)
        budget.reserve(bytes: 5, on: external, skipTarget: nil)
        precondition(budget.shortfall == nil)
        budget.reserve(bytes: 1, on: external, skipTarget: nil)
        precondition(budget.shortfall?.volume == source && budget.shortfall?.required == 6)
        let low = Importer(settings: config, capacity: space(11))
        let scans = low.scanSources([source])
        let blocked = low.runImport(scans: scans)
        precondition(blocked.preflightError?.contains("Not enough space") == true)
        precondition(!fm.fileExists(atPath: config.destinationRoot) && fm.fileExists(atPath: first.path))
        let unknown = Importer(settings: config, capacity: { _ in throw CocoaError(.fileReadUnknown) })
        precondition(unknown.runImport(scans: scans).preflightError != nil)
        let target = config.targetRoot.appendingPathComponent("photo/A.JPG")
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: target)
        for policy in [DuplicatePolicy.keepBoth, .overwrite] {
            config.duplicatePolicy = policy
            precondition(Importer(settings: config, capacity: space(8)).runImport(scans: scans).preflightError != nil)
        }
        let token = Progress(totalUnitCount: 1)
        let interrupted = Importer(settings: config, cancellation: token, stageCopy: { file, staging, _ in
            try fm.copyItem(at: file, to: staging)
            token.cancel()
        }, capacity: space(12)).runImport(scans: scans)
        precondition(interrupted.cancelled && interrupted.copied == 0 && interrupted.failed == 0)
        let preserved = try Data(contentsOf: target)
        let contents = try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        precondition(preserved == Data("existing".utf8) && contents == ["A.JPG"] && fm.fileExists(atPath: first.path))
        config.duplicatePolicy = .skip
        let stop = Progress(totalUnitCount: 1)
        let partial = Importer(settings: config, cancellation: stop, capacity: space(8)).runImport(scans: scans) {
            if $0.overallIndex == 2 { stop.cancel() }
        }
        precondition(partial.cancelled && partial.skipped == 1 && partial.copied == 1 && partial.failed == 0)
        precondition(partial.report(action: .move).contains("cancelled"))
        precondition(fm.fileExists(atPath: first.path) && fm.fileExists(atPath: second.path))
        precondition(!fm.fileExists(atPath: sidecar.path))
        precondition(fm.fileExists(atPath: config.targetRoot.appendingPathComponent("photo/A.XMP").path))
        let retry = Importer(settings: config, capacity: space(4))
        let done = retry.runImport(scans: retry.scanSources([source]))
        precondition(!done.cancelled && done.copied == 1 && done.skipped == 1)
    }

    static func checkDestinationPlanning(root: URL, settings: AppSettings) throws {
        var config = settings
        config.destinationRoot = root.appendingPathComponent("photos  and  films").path
        config.importDateFormat = "yyyy-MM-dd"
        config.photoFolderName = "stills"
        config.videoFolderName = "movies"
        config.sameFolderName = "assets"
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let fileDay = day.addingTimeInterval(-86400 * 7)
        for layout in DestinationMode.allCases {
            config.destinationMode = layout
            for source in DateSource.allCases {
                config.dateSource = source
                let plan = DestinationPlanner(settings: config, importDate: day)
                let paths = plan.previewPaths
                precondition(paths.count == (layout == .same ? 1 : 2))
                for type in [MediaType.photo, .video] {
                    let path = type == .photo ? paths.first! : paths.last!
                    let actual = plan.destinationDir(type: type, fileDate: fileDay)
                    if source == .fileDate {
                        precondition(path.hasSuffix("/FILE_DATE"))
                        precondition(actual != plan.destinationDir(type: type))
                        precondition(actual.deletingLastPathComponent().path == (path as NSString).deletingLastPathComponent)
                    } else {
                        precondition(path == actual.path)
                    }
                }
            }
        }
        let fm = FileManager.default
        let card = root.appendingPathComponent("dated-card")
        try fm.createDirectory(at: card, withIntermediateDirectories: true)
        let photo = card.appendingPathComponent("A.JPG")
        try Data([1]).write(to: photo)
        try Data([2]).write(to: card.appendingPathComponent("A.XMP"))
        config.dateSource = .fileDate
        config.destinationMode = .custom
        let importer = Importer(settings: config, importDate: day)
        let scans = importer.scanSources([card])
        let result = importer.runImport(scans: scans)
        // A manually chosen local directory must never become an eject target.
        var local = TransferResult()
        let manager = VolumeManager(settings: config, cancellation: Progress(totalUnitCount: 1))
        let manual = SourceScan(source: URL(fileURLWithPath: "/Users/Shared/manual"),
                                photoFiles: [], videoFiles: [], companionFiles: [])
        manager.ejectSources([manual], result: &local)
        precondition(local.ejectFailures.isEmpty && !local.cancelled)
        let date = try photo.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let folder = DestinationPlanner(settings: config, importDate: day)
            .destinationDir(type: .photo, fileDate: date.creationDate ?? date.contentModificationDate)
        let files = try fm.contentsOfDirectory(atPath: folder.path)
        precondition(result.copied == 2 && files.sorted() == ["A.JPG", "A.XMP"])
    }

    static func checkStagingFailures(root: URL, settings: AppSettings) throws {
        let fm = FileManager.default
        var config = settings
        config.action = .move
        config.duplicatePolicy = .overwrite
        config.destinationRoot = root.appendingPathComponent("atomic-output").path
        let card = root.appendingPathComponent("atomic-source")
        let source = card.appendingPathComponent("A.JPG")
        let target = config.targetRoot.appendingPathComponent("photo/A.JPG")
        try fm.createDirectory(at: card, withIntermediateDirectories: true)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("original".utf8)
        let existing = Data("existing".utf8)
        try original.write(to: source)
        try existing.write(to: target)
        for throwDuringCopy in [true, false] {
            let importer = Importer(settings: config, stageCopy: { _, staging, update in
                try Data([42]).write(to: staging)
                update(1)
                if throwDuringCopy { throw CocoaError(.fileWriteOutOfSpace) }
                // A short successful write must also fail staged size validation.
            })
            var updates: [ProgressUpdate] = []
            let result = importer.runImport(scans: importer.scanSources([card])) { updates.append($0) }
            precondition(result.failed == 1 && result.copied == 0 && !result.cancelled)
            let preservedSource = try Data(contentsOf: source)
            let preservedTarget = try Data(contentsOf: target)
            precondition(preservedSource == original && preservedTarget == existing)
            let files = try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
            precondition(files == ["A.JPG"])
            precondition(updates.last?.transfer.copiedBytes == 1 && updates.last?.transfer.remainingBytes == 0)
        }
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--sony-dual-slot") {
            // Optional read-only hardware test. Do not run any import on the camera.
            var settings = AppSettings.default
            settings.activeDeviceID = ImportTarget.djiMini5Pro.rawValue
            UserDefaults.standard.setVolatileDomain([
                "CameraFileSortSwift.Settings": try JSONEncoder().encode(settings)
            ], forName: UserDefaults.argumentDomain)
            let state = AppState()
            for _ in 0..<200 {
                if state.selectedCards.count == 2 { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let selected = state.selectedCards
            precondition(selected.count == 2 && state.settings.activeDeviceID == ImportTarget.sonyA1II.rawValue)
            state.settings.activeDeviceID = ImportTarget.djiMini5Pro.rawValue
            state.scanMediaCounts()
            for _ in 0..<600 {
                if !state.isScanning { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            precondition(!state.isScanning && state.alert == nil && selected == state.selectedCards)
            precondition(state.settings.activeDeviceID == ImportTarget.sonyA1II.rawValue)
            print("Dual-slot launch and Scan Media passed.", state.detectionMessage, state.lastScanSummary)
            return
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            return url
        }
        try checkDetection(root)
        try VolumeChecks.run(root: root)
        var settings = AppSettings.default
        settings.destinationRoot = root.appendingPathComponent("kuva/import").path
        settings.ejectAfter = false
        settings.dateSource = .none
        settings.duplicatePolicy = .skip
        try checkSpaceAndCancellation(root: root, settings: settings)
        try checkStagingFailures(root: root, settings: settings)
        try checkDestinationPlanning(root: root, settings: settings)
        let photo = try write("card1/A.JPG", "photo")
        _ = try write("card1/A.XMP", "sidecar")
        _ = try write("card2/B.MP4", "video")
        try fm.createDirectory(at: root.appendingPathComponent("card1/fake.JPG"), withIntermediateDirectories: true)
        let sources = ["card1", "card2"].map { root.appendingPathComponent($0) }
        for target in ImportTarget.allCases {
            settings.selectedTarget = target
            let importer = Importer(settings: settings)
            let counts = importer.mediaCounts(sources + [sources[0]])
            precondition(counts.photos == 1 && counts.videos == 1 && counts.errors.isEmpty)
            let scans = importer.scanSources(sources)
            precondition(scans.count == 2, "Both card results must survive")
            precondition(scans.reduce(0) { $0 + $1.photoFiles.count } == 1)
            precondition(importer.importSummary(scans: scans) == (3, false))
            let result = importer.runImport(scans: scans)
            precondition(result.copied == 3 && result.failed == 0, String(describing: result))
            precondition(fm.fileExists(atPath: settings.targetRoot.appendingPathComponent("photo/A.JPG").path))
            precondition(fm.fileExists(atPath: settings.targetRoot.appendingPathComponent("video/B.MP4").path))
            precondition(importer.runImport(scans: importer.scanSources(sources)).skipped == 3)
        }
        settings.duplicatePolicy = .keepBoth
        var importer = Importer(settings: settings)
        precondition(importer.runImport(scans: importer.scanSources(sources)).copied == 3)
        precondition(fm.fileExists(atPath: settings.targetRoot.appendingPathComponent("photo/A_1.JPG").path))
        settings.duplicatePolicy = .overwrite
        importer = Importer(settings: settings)
        try Data("replacement".utf8).write(to: photo)
        precondition(importer.runImport(scans: importer.scanSources(sources)).failed == 0)
        let destination = settings.targetRoot.appendingPathComponent("photo/A.JPG")
        let replaced = try String(contentsOf: destination, encoding: .utf8)
        precondition(replaced == "replacement")
        let stale = importer.scanSources(sources)
        try fm.removeItem(at: photo)
        let failed = importer.runImport(scans: stale)
        precondition(failed.failed == 1)
        precondition(failed.transferFailures.contains { $0.contains(photo.path) }, "Reports must identify the full failed source path")
        let preserved = try String(contentsOf: destination, encoding: .utf8)
        precondition(preserved == "replacement", "Failed overwrite must preserve existing file")
        let encoded = try JSONEncoder().encode(AppSettings.default)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        precondition(decoded.selectedTarget == .misc)
        settings.selectedTarget = .sonyA1II
        settings.destinationMode = .same
        settings.sameFolderName = "all"
        settings.dateSource = .importDate
        settings.importDateFormat = "yyyy-MM-dd"
        importer = Importer(settings: settings)
        let result = importer.runImport(scans: importer.scanSources([sources[1]]))
        precondition(result.copied == 1 && result.failed == 0)

        // Leaving a card unformatted must not recopy earlier imports on a new day.
        var daily = AppSettings.default
        daily.destinationRoot = root.appendingPathComponent("daily-imports").path
        daily.selectedTarget = .djiPocket4Pro
        daily.ejectAfter = false
        let dayA = Date(timeIntervalSince1970: 1_790_424_000)
        let dayB = dayA.addingTimeInterval(86_400)
        let oldClip = try write("daily-card/OLD.MP4", "old video")
        _ = try write("daily-card/OLD.LRF", "old proxy")
        let dailySource = [oldClip.deletingLastPathComponent()]
        let firstDay = Importer(settings: daily, importDate: dayA)
        precondition(firstDay.runImport(scans: firstDay.scanSources(dailySource)).copied == 2)
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.dateFormat = daily.importDateFormat
        let firstFolder = daily.targetRoot.appendingPathComponent("video/" + dateFormatter.string(from: dayA))
        let secondFolder = daily.targetRoot.appendingPathComponent("video/" + dateFormatter.string(from: dayB))
        _ = try write("daily-card/NEW.MP4", "new video")
        var secondDay = Importer(settings: daily, importDate: dayB)
        var dailyProgress: [Double] = []
        let secondResult = secondDay.runImport(scans: secondDay.scanSources(dailySource)) { dailyProgress.append($0.overallProgress) }
        precondition(secondResult.copied == 1 && secondResult.skipped == 2 && secondResult.failed == 0)
        precondition(dailyProgress.last == 1)
        precondition(!fm.fileExists(atPath: secondFolder.appendingPathComponent("OLD.MP4").path))
        precondition(!fm.fileExists(atPath: secondFolder.appendingPathComponent("OLD.LRF").path))
        precondition(fm.fileExists(atPath: secondFolder.appendingPathComponent("NEW.MP4").path))

        // Prior imports are skipped under every collision policy, including move;
        // skipping must leave the source intact.
        try fm.removeItem(at: dailySource[0].appendingPathComponent("NEW.MP4"))
        for policy in DuplicatePolicy.allCases {
            daily.duplicatePolicy = policy
            daily.action = .move
            secondDay = Importer(settings: daily, importDate: dayB, capacity: { _ in
                DestinationCapacity(volume: root, available: 0, caseSensitive: true)
            })
            let repeated = secondDay.runImport(scans: secondDay.scanSources(dailySource))
            precondition(repeated.skipped == 2 && repeated.copied == 0 && repeated.failed == 0)
            precondition(fm.fileExists(atPath: oldClip.path))
        }
        daily.action = .copy
        daily.duplicatePolicy = .skip

        // Same filename and size do not prove equality, even with matching dates.
        let oldDate = try fm.attributesOfItem(atPath: oldClip.path)[.modificationDate]!
        try Data("NEW video".utf8).write(to: oldClip)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldClip.path)
        secondDay = Importer(settings: daily, importDate: dayB)
        let changed = secondDay.runImport(scans: secondDay.scanSources(dailySource))
        precondition(changed.copied == 1 && changed.skipped == 1 && changed.failed == 0)
        let changedContents = try String(contentsOf: secondFolder.appendingPathComponent("OLD.MP4"), encoding: .utf8)
        precondition(changedContents == "NEW video")

        // Deleted prior copies must be restored; sidecars are checked independently.
        try fm.removeItem(at: firstFolder.appendingPathComponent("OLD.LRF"))
        let restored = secondDay.runImport(scans: secondDay.scanSources(dailySource))
        precondition(restored.copied == 1 && restored.skipped == 1 && restored.failed == 0)
        daily.selectedTarget = .sonyA1II
        let otherDevice = Importer(settings: daily, importDate: dayB)
        precondition(otherDevice.runImport(scans: otherDevice.scanSources(dailySource)).copied == 2)

        // Archive filtering must match case-insensitively and include sidecars.
        var filteredSettings = AppSettings.default
        filteredSettings.destinationRoot = root.appendingPathComponent("filtered-output").path
        filteredSettings.ejectAfter = false
        let filteredSource = try write("filtered-card/CAPTURE.ARW", "raw bytes")
        _ = try write("filtered-card/CAPTURE.XMP", "metadata")
        _ = try write("filtered-output/Misc/photo/older/capture.arw", "raw bytes")
        _ = try write("filtered-output/Misc/photo/older/capture.xmp", "metadata")
        _ = try write("filtered-output/Misc/photo/older/UNRELATED.ARW", "unrelated")
        let filteredImporter = Importer(settings: filteredSettings, importDate: dayB)
        let filteredResult = filteredImporter.runImport(scans: filteredImporter.scanSources([filteredSource.deletingLastPathComponent()]))
        precondition(filteredResult.skipped == 2 && filteredResult.copied == 0 && filteredResult.failed == 0)

        // Missing sources must be an explicit failure, never a successful empty import.
        var audit = AppSettings.default
        audit.destinationRoot = root.appendingPathComponent("audit").path
        audit.dateSource = .none
        audit.ejectAfter = false
        audit.duplicatePolicy = .overwrite
        var auditImporter = Importer(settings: audit)
        let missing = auditImporter.scanSources([root.appendingPathComponent("missing-card")])
        precondition(missing.flatMap(\.errors).count == 1)
        precondition(auditImporter.runImport(scans: missing).failed == 1)
        precondition(!auditImporter.mediaCounts([root.appendingPathComponent("missing-card")]).errors.isEmpty)

        // Custom paths cannot escape the device root.
        audit.destinationMode = .custom
        audit.photoFolderName = "../escaped"
        precondition(audit.destinationConfigurationError != nil)
        auditImporter = Importer(settings: audit)
        precondition(auditImporter.runImport(scans: auditImporter.scanSources([sources[1]])).failed == 1)
        audit.destinationMode = .separate
        audit.photoFolderName = "photo"
        audit.dateSource = .importDate
        audit.importDateFormat = "../../yyyy"
        precondition(audit.destinationConfigurationError != nil)
        audit.dateSource = .none

        // Reject device-folder symlinks without writing through them.
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createDirectory(at: URL(fileURLWithPath: audit.destinationRoot), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: audit.targetRoot, withDestinationURL: outside)
        auditImporter = Importer(settings: audit)
        precondition(auditImporter.runImport(scans: auditImporter.scanSources([sources[1]])).failed == 1)
        let outsideContents = try fm.contentsOfDirectory(atPath: outside.path)
        precondition(outsideContents.isEmpty)
        try fm.removeItem(at: audit.targetRoot)

        // Guard overlap in the engine, including callers that bypass AppState.
        audit.destinationRoot = sources[1].path
        auditImporter = Importer(settings: audit)
        precondition(auditImporter.runImport(scans: auditImporter.scanSources([sources[1]])).failed == 1)

        // Old metadata-only manifests must not suppress a missing destination.
        audit.destinationRoot = root.appendingPathComponent("history").path
        audit.duplicatePolicy = .skip
        try fm.createDirectory(at: audit.targetRoot, withIntermediateDirectories: true)
        try Data("[\"B.MP4|5|0\"]".utf8).write(to: audit.targetRoot.appendingPathComponent(".camera_transfer_manifest.json"))
        auditImporter = Importer(settings: audit)
        precondition(auditImporter.runImport(scans: auditImporter.scanSources([sources[1]])).copied == 1)

        // Separate sources sharing a display name must each finish at 100%.
        _ = try write("one/CARD/ONE.JPG", "one")
        _ = try write("two/CARD/TWO.JPG", "two")
        var promptCheck = settings
        promptCheck.destinationRoot = root.appendingPathComponent("prompt-check").path
        promptCheck.duplicatePolicy = .prompt
        let checker = Importer(settings: promptCheck)
        let firstCard = try write("first/FRAME.JPG", "first").deletingLastPathComponent()
        let secondCard = try write("second/frame.JPG", "second").deletingLastPathComponent()
        _ = try write("first/frame.XMP", "metadata")
        _ = try write("second/OTHER.XMP", "unrelated")
        precondition(checker.importSummary(scans: checker.scanSources([firstCard])) == (2, false))
        precondition(checker.importSummary(scans: checker.scanSources([firstCard, secondCard])) == (3, true))
        let sameNames = ["one/CARD", "two/CARD"].map { root.appendingPathComponent($0) }
        var progress: [Double] = []
        let scan = auditImporter.scanSources(sameNames)
        let auditResult = auditImporter.runImport(scans: scan) { progress.append($0.cardProgress) }
        precondition(auditResult.copied == 2 && progress.allSatisfy { $0 >= 0 && $0 <= 1 })

        // Moving only removes source after committing a complete destination.
        let moving = try write("move/C.JPG", "move me")
        audit.action = .move
        auditImporter = Importer(settings: audit)
        let moved = auditImporter.runImport(scans: auditImporter.scanSources([moving.deletingLastPathComponent()]))
        precondition(moved.copied == 1 && moved.failed == 0)
        precondition(!fm.fileExists(atPath: moving.path))
        precondition(fm.fileExists(atPath: audit.targetRoot.appendingPathComponent("photo/C.JPG").path))

        // Losing a source between transfers must retain every uncommitted original.
        let interruptedCard = root.appendingPathComponent("interrupt-card")
        _ = try write("interrupt-card/A.JPG", "first")
        _ = try write("interrupt-card/B.JPG", "second")
        var faultSettings = audit
        faultSettings.destinationRoot = root.appendingPathComponent("interrupt-output").path
        let faultImporter = Importer(settings: faultSettings)
        let parkedCard = root.appendingPathComponent("disconnected-card")
        var sourceRemoved = false
        let interrupted = faultImporter.runImport(scans: faultImporter.scanSources([interruptedCard])) { update in
            if update.overallIndex == 1 && !sourceRemoved {
                do { try fm.moveItem(at: interruptedCard, to: parkedCard); sourceRemoved = true }
                catch { preconditionFailure("Cannot inject source failure: \(error)") }
            }
        }
        precondition(sourceRemoved && interrupted.copied == 1 && interrupted.failed == 1)
        precondition(fm.fileExists(atPath: parkedCard.appendingPathComponent("B.JPG").path))
        precondition(!fm.fileExists(atPath: faultSettings.targetRoot.appendingPathComponent("photo/B.JPG").path))

        // Denied destination writes must preserve both move sources and old copies.
        do {
            faultSettings.destinationRoot = root.appendingPathComponent("denied-output").path
            faultSettings.duplicatePolicy = .overwrite
            let deniedTarget = faultSettings.targetRoot.appendingPathComponent("video/B.MP4")
            try fm.createDirectory(at: deniedTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("protected".utf8).write(to: deniedTarget)
            let directory = deniedTarget.deletingLastPathComponent().path
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }
            let deniedImporter = Importer(settings: faultSettings)
            let denied = deniedImporter.runImport(scans: deniedImporter.scanSources([sources[1]]))
            precondition(denied.failed == 1 && denied.copied == 0)
            precondition(fm.fileExists(atPath: sources[1].appendingPathComponent("B.MP4").path))
            let contents = try Data(contentsOf: deniedTarget)
            precondition(contents == Data("protected".utf8))
            let remaining = try fm.contentsOfDirectory(atPath: directory)
            precondition(!remaining.contains { $0.hasPrefix(".camera-transfer-") })
        }

        // Keep-both must retain the same suffix for a photo and its sidecar.
        let paired = try write("paired/D.JPG", "new photo")
        _ = try write("paired/D.XMP", "metadata")
        try Data("old photo".utf8).write(to: audit.targetRoot.appendingPathComponent("photo/D.JPG"))
        audit.action = .copy
        audit.duplicatePolicy = .keepBoth
        auditImporter = Importer(settings: audit)
        let pairedResult = auditImporter.runImport(scans: auditImporter.scanSources([paired.deletingLastPathComponent()]))
        precondition(pairedResult.copied == 2 && pairedResult.duplicates == 1)
        precondition(fm.fileExists(atPath: audit.targetRoot.appendingPathComponent("photo/D_1.JPG").path))
        precondition(fm.fileExists(atPath: audit.targetRoot.appendingPathComponent("photo/D_1.XMP").path))

        // RAW + JPEG captures must share the sidecar's suffix when either collides.
        let rawPair = try write("raw-paired/E.JPG", "jpeg")
        _ = try write("raw-paired/E.ARW", "raw")
        _ = try write("raw-paired/E.XMP", "shared metadata")
        try Data("old raw".utf8).write(to: audit.targetRoot.appendingPathComponent("photo/E.ARW"))
        let rawPairResult = auditImporter.runImport(scans: auditImporter.scanSources([rawPair.deletingLastPathComponent()]))
        precondition(rawPairResult.copied == 3 && rawPairResult.failed == 0)
        for ext in ["JPG", "ARW", "XMP"] {
            precondition(fm.fileExists(atPath: audit.targetRoot.appendingPathComponent("photo/E_1." + ext).path), "RAW, JPEG and sidecar must share a suffix")
        }

        var managed = AppSettings.default
        managed.selectedTarget = .djiAvata2
        precondition(managed.selectedDevice.name == "DJI Avata 2")
        precondition(managed.addDevice(named: "  Nikon Z8  ") == nil)
        let newID = managed.activeDeviceID
        precondition(managed.selectedDevice.name == "Nikon Z8")
        precondition(managed.addDevice(named: "nikon z8") != nil)
        precondition(managed.addDevice(named: "NikonZ8") != nil)
        precondition(ImportDevice(id: "test", name: "Sony A1 II").folderName == "SonyA1II")
        precondition(managed.addDevice(named: "../escape") != nil)
        precondition(managed.renameDevice(newID, to: "Nikon Z9") == nil)
        precondition(managed.activeDeviceID == newID)
        precondition(managed.targetRoot.lastPathComponent == "NikonZ9")
        managed = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(managed))
        precondition(managed.selectedDevice.name == "Nikon Z9")
        precondition(managed.renameDevice(newID, to: "Nikon Z9", folderName: "  nikon-z9  ") == nil)
        precondition(managed.targetRoot.lastPathComponent == "nikon-z9")
        precondition(managed.selectedDevice.name == "Nikon Z9")
        precondition(managed.renameDevice(newID, to: "Nikon Z9 Camera") == nil)
        precondition(managed.selectedDevice.folderName == "nikon-z9", "Display-name edits preserve custom folders")
        precondition(managed.addDevice(named: "Another camera", folderName: "NIKON-Z9") != nil)
        precondition(managed.renameDevice(newID, to: "Nikon Z9", folderName: "../escape") != nil)
        precondition(managed.selectedDevice.folderName == "nikon-z9")
        managed = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(managed))
        precondition(managed.selectedDevice.customFolderName == "nikon-z9")
        managed.destinationRoot = root.appendingPathComponent("custom-device-folder").path
        managed.ejectAfter = false
        managed.dateSource = .none
        let customFolderImporter = Importer(settings: managed)
        precondition(customFolderImporter.runImport(scans: customFolderImporter.scanSources([sources[1]])).copied == 1)
        precondition(fm.fileExists(atPath: root.appendingPathComponent("custom-device-folder/nikon-z9/video/B.MP4").path))
        precondition(managed.renameDevice(newID, to: "Nikon Z9", folderName: "") == nil)
        precondition(managed.selectedDevice.customFolderName == nil && managed.selectedDevice.folderName == "NikonZ9")
        let legacyDevice = try JSONDecoder().decode(ImportDevice.self, from: Data(#"{"id":"legacy","name":"Old Camera"}"#.utf8))
        precondition(legacyDevice.folderName == "OldCamera")
        managed.removeDevice(newID)
        precondition(managed.activeDeviceID != newID)
        for device in managed.availableDevices { managed.removeDevice(device.id) }
        precondition(managed.availableDevices.count == 1)
        precondition(!managed.selectedDevice.name.isEmpty)
        var oldSettings = AppSettings.default
        oldSettings.destinationRoot = "/temporary/last-used"
        UserDefaults.standard.setVolatileDomain([
            "CameraFileSortSwift.Settings": try JSONEncoder().encode(oldSettings),
            "CameraFileSortSwift.DefaultRoot": root.path
        ], forName: UserDefaults.argumentDomain)
        let state = AppState()
        precondition(state.settings.destinationRoot == root.path, "Saved default wins at launch")
        UserDefaults.standard.setVolatileDomain([
            "CameraFileSortSwift.Settings": try JSONEncoder().encode(oldSettings)
        ], forName: UserDefaults.argumentDomain)
        // Explicit empty default masks any real user preference without modifying it.
        UserDefaults.standard.setVolatileDomain([
            "CameraFileSortSwift.Settings": try JSONEncoder().encode(oldSettings),
            "CameraFileSortSwift.DefaultRoot": ""
        ], forName: UserDefaults.argumentDomain)
        precondition(AppState().settings.destinationRoot.isEmpty)
        // Duplicate choice must keep the import locked until completion.
        var promptSettings = audit
        promptSettings.action = .copy
        promptSettings.duplicatePolicy = .prompt
        UserDefaults.standard.setVolatileDomain([
            "CameraFileSortSwift.Settings": try JSONEncoder().encode(promptSettings),
            "CameraFileSortSwift.DefaultRoot": promptSettings.destinationRoot
        ], forName: UserDefaults.argumentDomain)
        let cancelledState = AppState()
        cancelledState.selectedCards = [sources[1]]
        cancelledState.startImport()
        cancelledState.cancelImport()
        precondition(cancelledState.isImporting && cancelledState.isCancelling)
        for _ in 0..<200 {
            if !cancelledState.isImporting { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(cancelledState.importCancelled && !cancelledState.isImporting && !cancelledState.isCancelling)
        precondition(cancelledState.overallProgress == 0 && cancelledState.importReport?.result.cancelled == true)
        let paused = AppState()
        paused.selectedCards = [sources[1]]
        paused.startImport()
        for _ in 0..<200 {
            if paused.alert != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(paused.alert?.buttons.count == 3)
        paused.cancelImport()
        precondition(paused.alert == nil && paused.importCancelled && !paused.isImporting)
        let promptState = AppState()
        promptState.selectedCards = Set([sources[1]])
        promptState.startImport()
        for _ in 0..<200 {
            if promptState.alert != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(promptState.alert?.buttons.count == 3)
        precondition(promptState.isImporting)
        promptState.alert?.onSelect?(.skip)
        precondition(promptState.isImporting, "Choosing a policy must not unlock the import")
        for _ in 0..<200 {
            if !promptState.isImporting { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(!promptState.isImporting && !promptState.importHadErrors)
        precondition(promptState.processedCount == promptState.totalCount)
        let completedReport = promptState.lastImportReport
        precondition(completedReport?.contains("Destination: ") == true)
        guard let completion = promptState.importReport else { preconditionFailure("Missing completion report") }
        precondition(completion.destination == promptSettings.targetRoot)
        precondition(completion.title == "All files skipped" && completion.result.skipped == 1)
        precondition(completion.verb == "Copied" && !completion.hasIssues)
        let ejectIssue = ImportReport(device: completion.device, destination: completion.destination, action: .move,
                                      duration: .seconds(2), result: TransferResult(copied: 4, ejectFailures: ["Busy"]))
        precondition(ejectIssue.hasIssues && ejectIssue.verb == "Moved" && ejectIssue.title.contains("eject"))

        promptState.importReport = nil
        precondition(promptState.lastImportReport == completedReport, "Dismissing completion must retain the report")

        let reportFailures = (1...10).map { "/card/failed-\($0).ARW -> /output/failed-\($0).ARW: denied" }
        let report = TransferResult(copied: 2, skipped: 3, duplicates: 3, failed: 10,
                                    transferFailures: reportFailures, ejectFailures: ["CARD: busy"]).report(action: .move)
        precondition(report.contains("Moved 2. Skipped 3. Duplicates 3. Failed 10."))
        precondition(reportFailures.allSatisfy { report.contains($0) }, "The report must include failures beyond the dialog's six-file limit")
        precondition(report.contains("Eject issues:\nCARD: busy"))

        let unreadableSources = (1...8).map { root.appendingPathComponent("unreadable-\($0)") }
        promptState.selectedCards = Set(unreadableSources)
        promptState.startImport()
        for _ in 0..<200 {
            if !promptState.isImporting { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(!promptState.isImporting && promptState.importHadErrors)
        precondition(unreadableSources.allSatisfy { promptState.lastImportReport?.contains($0.path) == true })

        if CommandLine.arguments.contains("--performance") {
            let benchmarkSource = root.appendingPathComponent("benchmark/source")
            try fm.createDirectory(at: benchmarkSource, withIntermediateDirectories: true)
            let small = Data(repeating: 65, count: 4096)
            let large = Data(repeating: 66, count: 1024 * 1024)
            for index in 0..<1000 {
                try small.write(to: benchmarkSource.appendingPathComponent("PHOTO_\(index).JPG"))
                try small.write(to: benchmarkSource.appendingPathComponent("PHOTO_\(index).XMP"))
            }
            for index in 0..<50 {
                try large.write(to: benchmarkSource.appendingPathComponent("VIDEO_\(index).MP4"))
            }
            var benchmarkSettings = AppSettings.default
            benchmarkSettings.destinationRoot = root.appendingPathComponent("benchmark/output").path
            benchmarkSettings.ejectAfter = false
            benchmarkSettings.dateSource = .none
            let benchmark = Importer(settings: benchmarkSettings)
            let scanStart = Date()
            let scans = benchmark.scanSources([benchmarkSource])
            let scanSeconds = Date().timeIntervalSince(scanStart)
            let summary = benchmark.importSummary(scans: scans)
            precondition(summary == (2050, false))
            print(String(format: "Scan including import preparation: %.3fs", Date().timeIntervalSince(scanStart)))
            let copyStart = Date()
            let copied = benchmark.runImport(scans: scans)
            let copySeconds = Date().timeIntervalSince(copyStart)
            precondition(copied.copied == 2050 && copied.failed == 0)
            print(String(format: "Synthetic APFS benchmark: 2,050 files (1,000 photos, 1,000 sidecars, 50 videos); scan %.3fs; copy %.3fs.", scanSeconds, copySeconds))

            let countStart = Date()
            let counts = benchmark.mediaCounts([benchmarkSource])
            precondition(counts.photos == 1000 && counts.videos == 50 && counts.errors.isEmpty)
            print(String(format: "Count-only scan: %.3fs", Date().timeIntervalSince(countStart)))

            // Exercise many comparison chunks without allocating the fixture in RAM.
            let largeSource = root.appendingPathComponent("large-card")
            try fm.createDirectory(at: largeSource, withIntermediateDirectories: true)
            let largeFile = largeSource.appendingPathComponent("LARGE.MP4")
            precondition(fm.createFile(atPath: largeFile.path, contents: nil))
            let handle = try FileHandle(forWritingTo: largeFile)
            try handle.truncate(atOffset: 512 * 1024 * 1024)
            try handle.close()
            benchmarkSettings.destinationRoot = root.appendingPathComponent("large-output").path
            benchmarkSettings.dateSource = .importDate
            let first = Importer(settings: benchmarkSettings, importDate: dayA)
            precondition(first.runImport(scans: first.scanSources([largeSource])).copied == 1)
            let repeated = Importer(settings: benchmarkSettings, importDate: dayB)
            let largeResult = repeated.runImport(scans: repeated.scanSources([largeSource]))
            precondition(largeResult.skipped == 1 && largeResult.failed == 0)
            print("512 MiB prior-import comparison passed (measure peak memory with /usr/bin/time -l).")
        }
        // Byte counters describe data copied, never skipped workload. Sidecars count too.
        var byteSettings = AppSettings.default
        byteSettings.destinationRoot = root.appendingPathComponent("byte-output").path
        byteSettings.ejectAfter = false
        byteSettings.dateSource = .none
        byteSettings.duplicatePolicy = .skip
        let bytePhoto = try write("byte-source/PHOTO.JPG", "1234567890")
        _ = try write("byte-source/PHOTO.XMP", "1234")
        let byteImporter = Importer(settings: byteSettings)
        let byteSource = [bytePhoto.deletingLastPathComponent()]
        var byteUpdates: [ProgressUpdate] = []
        let byteResult = byteImporter.runImport(scans: byteImporter.scanSources(byteSource)) { byteUpdates.append($0) }
        precondition(byteResult.copied == 2 && byteResult.failed == 0)
        precondition(byteUpdates.last?.transfer.copiedBytes == 14)
        precondition(byteUpdates.last?.transfer.totalBytes == 14)
        precondition(byteUpdates.last?.transfer.remainingBytes == 0)
        precondition(byteUpdates.contains { $0.overallIndex == 0 && $0.transfer.copiedBytes > 0 }, "Copy bytes must be published before a file completes")
        precondition(zip(byteUpdates, byteUpdates.dropFirst()).allSatisfy { $0.transfer.copiedBytes <= $1.transfer.copiedBytes })
        byteUpdates.removeAll()
        let byteSkipped = byteImporter.runImport(scans: byteImporter.scanSources(byteSource)) { byteUpdates.append($0) }
        precondition(byteSkipped.skipped == 2 && byteSkipped.failed == 0)
        precondition(byteUpdates.allSatisfy { $0.transfer.copiedBytes == 0 && $0.transfer.bytesPerSecond == nil && $0.transfer.estimatedSecondsRemaining == nil })
        precondition(byteUpdates.last?.transfer.remainingBytes == 0)
        let timed = TransferProgress(copiedBytes: 20_000_000, totalBytes: 100_000_000, remainingBytes: 80_000_000, elapsed: 2, isCopying: true)
        precondition(timed.bytesPerSecond == 10_000_000 && timed.estimatedSecondsRemaining == 8)
        precondition(timed.speedText == "10.0 MB/s" && timed.bytesText.contains("20 MB"))
        precondition(TransferProgress(copiedBytes: 10, elapsed: 0.5, isCopying: true).bytesPerSecond == nil)
        precondition(timed.bytesText.contains("100 MB") && timed.remainingText == "About 8 sec remaining")
        precondition(byteUpdates.last?.transfer.totalBytes == 0)
        // Force real data callbacks even on a single APFS volume.
        let video = try write("large-source/LARGE.MP4", "")
        let payload = Data(repeating: 73, count: 16 * 1024 * 1024)
        try payload.write(to: video)
        let streaming = Importer(settings: byteSettings, stageCopy: { source, destination, update in
            try FileTransfer.copyWithProgress(source, to: destination, allowClone: false, onBytes: update)
        })
        var intermediate = false
        let large = streaming.runImport(scans: streaming.scanSources([video.deletingLastPathComponent()])) { update in
            if update.transfer.copiedBytes > 0 && update.transfer.copiedBytes < payload.count {
                intermediate = true
                precondition(update.overallIndex == 0 && update.overallProgress > 0 && update.overallProgress < 1)
                precondition(update.cardProgress == update.overallProgress)
            }
        }
        precondition(large.copied == 1 && intermediate)
        let videoCopy = try Data(contentsOf: byteSettings.targetRoot.appendingPathComponent("video/LARGE.MP4"))
        precondition(videoCopy == payload)
        print("Passed: live transfer progress, sidecars, skipped bytes, speed and time estimates.")

        print("Passed: capacity checks, safe cancellation, path containment, symlinks, missing and interrupted sources, denied writes, stale manifests, same-name progress, move commit, device management, saved default restoration, empty default, all targets, multi-card scans, regular files, sidecars, manifests, skip, keep-both, overwrite, failed overwrite preservation, legacy decoding, shared/date layout.")
    }
}
