import AppKit
import Darwin
import Foundation

struct VolumeManager {
    let settings: AppSettings
    let cancellation: Progress

    func ejectSources(_ scans: [SourceScan], result: inout TransferResult) {
        for target in ejectTargets(for: scans) {
            if cancellation.isCancelled { result.cancelled = true; break }
            if let failure = eject(target: target) {
                result.ejectFailures.append("\(target.displayName): \(failure)")
            }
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
            return selectedWholeDisks.contains(metadata.wholeDiskIdentifier) || !selectedGroupingKeys.isDisjoint(with: metadata.cameraGroupingKeys)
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
