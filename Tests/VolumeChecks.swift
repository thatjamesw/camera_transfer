import Foundation

/// Deliberately has no live defaults. Every "eject" only records the requested operation.
private final class FakeVolumes: VolumeSystem {
    var mounted = ["A"]
    var folders: Set<String> = []
    var info: [String: [String: Any]] = [:]
    var properties = VolumeProperties(isInternal: false, isRemovable: true, isEjectable: false)
    var destination = "/tmp/output"
    var onValidate: (() -> Void)?
    var onEject: ((String) throws -> Void)?
    var requests: [String] = []
    var enumerations = 0

    func mountedVolumes() -> [URL] {
        enumerations += 1
        return mounted.map { URL(fileURLWithPath: "/Volumes/" + $0, isDirectory: true) }
    }

    func exists(_ url: URL) -> Bool {
        folders.contains(url.path) || mounted.contains { url.path == "/Volumes/" + $0 }
    }

    func resolvedPath(_ url: URL) -> String { destination }

    func diskInfo(for volume: URL) -> [String: Any]? { info[volume.lastPathComponent] }

    func properties(for volume: URL) throws -> VolumeProperties {
        onValidate?()
        return properties
    }

    func ejectVolume(_ volume: URL) throws { try record("volume:" + volume.lastPathComponent) }
    func ejectWholeDisk(_ identifier: String) throws { try record("disk:" + identifier) }

    private func record(_ request: String) throws {
        requests.append(request)
        try onEject?(request)
    }

    func run(_ sources: [String] = ["A/DCIM"], token: Progress = Progress(totalUnitCount: 1)) -> TransferResult {
        var config = AppSettings.default
        config.includePaths = ["DCIM"]
        let scans = sources.map {
            SourceScan(source: URL(fileURLWithPath: "/Volumes/" + $0, isDirectory: true),
                       photoFiles: [], videoFiles: [], companionFiles: [])
        }
        var result = TransferResult()
        VolumeManager(settings: config, cancellation: token, system: self).ejectSources(scans, result: &result)
        return result
    }
}

enum VolumeChecks {
    static func run(root: URL) throws {
        checkGrouping()
        checkGuards()
        checkCancellationAndErrors()
        try checkImporter(root: root)
        print("Passed: simulated camera volumes, eject protection, cancellation, failures and injected file queries.")
    }

    private static func checkGrouping() {
        let system = FakeVolumes()
        system.mounted = ["A", "B", "PMHOME", "Camera2", "SSD"]
        system.folders = ["/Volumes/B/DCIM", "/Volumes/Camera2/DCIM"]
        system.info = [
            "A": ["ParentWholeDisk": "disk1", "DeviceTreePath": "camera1"],
            "B": ["PartOfWhole": "disk2", "DeviceTreePath": "camera1"],
            "PMHOME": ["WholeDisk": true, "DeviceIdentifier": "disk1"],
            "Camera2": ["ParentWholeDisk": "disk3", "DeviceTreePath": "camera2"],
            "SSD": ["ParentWholeDisk": "disk4", "DeviceTreePath": "camera1"]
        ]
        let result = system.run(["A/DCIM", "A"])
        precondition(result.ejectFailures.isEmpty && system.requests == ["disk:disk1", "disk:disk2"])
        system.requests = []
        system.destination = "/Volumes/PMHOME/backups"
        let guarded = system.run()
        precondition(system.requests == ["disk:disk2"] && guarded.ejectFailures.count == 1)
        precondition(guarded.ejectFailures[0].contains("A, PMHOME"))
        system.requests = []
        system.destination = "/Volumes/AB/output"
        system.info["A"] = [:]
        system.info["B"] = nil
        precondition(system.run(["A", "A/DCIM"]).ejectFailures.isEmpty)
        precondition(system.requests == ["volume:A"])
    }

    private static func checkGuards() {
        let system = FakeVolumes()
        for destination in ["/Volumes/A", "/Volumes/A/photos"] {
            system.destination = destination
            precondition(system.run().ejectFailures.count == 1)
        }
        system.destination = "/tmp/output"
        system.properties = VolumeProperties(isInternal: true, isRemovable: true, isEjectable: true)
        precondition(system.run().ejectFailures.first?.contains("internal") == true)
        system.properties = VolumeProperties(isInternal: false, isRemovable: false, isEjectable: false)
        precondition(system.run().ejectFailures.count == 1)
        system.mounted = []
        precondition(system.run().ejectFailures.isEmpty)
        system.mounted = ["A"]
        system.properties = VolumeProperties(isInternal: false, isRemovable: false, isEjectable: true)
        system.info["A"] = ["ParentWholeDisk": "disk1"]
        system.onValidate = { [weak system] in system?.info["A"] = ["ParentWholeDisk": "disk9"] }
        precondition(system.run().ejectFailures.first?.contains("changed") == true)
        precondition(system.requests.isEmpty)
    }

    private static func checkCancellationAndErrors() {
        let system = FakeVolumes()
        let token = Progress(totalUnitCount: 1)
        token.cancel()
        precondition(system.run(token: token).cancelled && system.enumerations == 0)
        let duringValidation = Progress(totalUnitCount: 1)
        system.onValidate = { duringValidation.cancel() }
        precondition(system.run(token: duringValidation).cancelled && system.requests.isEmpty)
        system.onValidate = nil
        system.mounted = ["A", "B"]
        system.info["B"] = ["ParentWholeDisk": "disk2"]
        system.onEject = { request in
            throw importError(request == "volume:A" ? "busy" : "timed out")
        }
        let failed = system.run(["A", "B"])
        precondition(failed.ejectFailures == ["A: busy", "B: timed out"])
        precondition(failed.failed == 0 && !failed.cancelled)
        system.requests = []
        let betweenDevices = Progress(totalUnitCount: 1)
        system.onEject = { _ in betweenDevices.cancel() }
        precondition(system.run(["A", "B"], token: betweenDevices).cancelled)
        precondition(system.requests == ["volume:A"])
    }

    private static func checkImporter(root: URL) throws {
        var settings = AppSettings.default
        settings.destinationRoot = root.appendingPathComponent("injected-output").path
        settings.dateSource = .none
        settings.action = .copy
        settings.ejectAfter = true
        settings.duplicatePolicy = .prompt
        let photo = root.appendingPathComponent("photo.JPG")
        try Data([1, 2, 3]).write(to: photo)
        let scan = SourceScan(source: URL(fileURLWithPath: "/Volumes/A", isDirectory: true),
                              photoFiles: [photo], videoFiles: [], companionFiles: [])
        let system = FakeVolumes()
        var files = ImportFileQueries()
        files.entryExists = { $0.lastPathComponent == "photo.JPG" }
        let prompt = Importer(settings: settings, files: files, volumeSystem: system)
        precondition(prompt.importSummary(scans: [scan]).needsPrompt)
        settings.duplicatePolicy = .keepBoth
        let result = Importer(settings: settings, files: files, volumeSystem: system).runImport(scans: [scan])
        precondition(result.copied == 1 && result.duplicates == 1 && system.requests == ["volume:A"])
        let copied = try Data(contentsOf: settings.targetRoot.appendingPathComponent("photo/photo_1.JPG"))
        precondition(copied == Data([1, 2, 3]))
        system.requests = []
        let failed = Importer(settings: settings, stageCopy: { _, _, _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }, volumeSystem: system).runImport(scans: [scan])
        precondition(failed.failed == 1 && system.requests.isEmpty)
        files.size = { _ in nil }
        let unknown = Importer(settings: settings, files: files, volumeSystem: system).runImport(scans: [scan])
        precondition(unknown.preflightError != nil && system.requests.isEmpty)
    }
}
