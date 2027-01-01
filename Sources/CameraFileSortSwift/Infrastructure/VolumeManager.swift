import Foundation

struct VolumeManager {
    let settings: AppSettings
    let cancellation: Progress
    let system: any VolumeSystem

    init(settings: AppSettings, cancellation: Progress, system: any VolumeSystem = MacVolumeSystem()) {
        self.settings = settings
        self.cancellation = cancellation
        self.system = system
    }

    func ejectSources(_ scans: [SourceScan], result: inout TransferResult) {
        guard !cancellation.isCancelled else { result.cancelled = true; return }
        let targets = ejectTargets(for: scans)
        for target in targets {
            if cancellation.isCancelled { result.cancelled = true; break }
            do {
                try eject(target)
            } catch is CancellationError {
                result.cancelled = true
                return
            } catch {
                let failure = error.localizedDescription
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
        let values = try system.properties(for: volume)
        if values.isInternal {
            throw NSError(domain: "CameraFileSortSwift.Eject", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This volume is internal and cannot be ejected."
            ])
        }
        let canEject = values.isRemovable || values.isEjectable
        if !canEject {
            throw NSError(domain: "CameraFileSortSwift.Eject", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "This volume cannot be safely ejected."
            ])
        }
    }

    private func ejectTargets(for scans: [SourceScan]) -> [EjectTarget] {
        let selectedVolumes = scans.compactMap { mountedVolumeRoot(for: $0.source) }
        guard !selectedVolumes.isEmpty else { return [] }

        let mountedVolumes = system.mountedVolumes()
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
            if system.exists(volume.appendingPathComponent(rel)) {
                return true
            }
        }
        return false
    }

    private func eject(_ target: EjectTarget) throws {
        let volumes = target.volumes
        guard volumes.contains(where: system.exists) else { return }
        let output = system.resolvedPath(settings.targetRoot)
        for volume in volumes {
            guard system.exists(volume) else { throw importError("Volume disconnected. Device left mounted.") }
            try ensureVolumeIsEjectable(volume)
            if output == volume.path || output.hasPrefix(volume.path + "/") {
                throw importError("The destination is on this device; left mounted.")
            }
            // A card can be unplugged while gathering metadata. Never act on a stale disk number.
            if case .wholeDisk(let expected, _) = target,
               diskMetadata(for: volume)?.wholeDiskIdentifier != expected {
                throw importError("Device changed. Volume left mounted.")
            }
        }
        guard !cancellation.isCancelled else { throw CancellationError() }
        switch target {
        case .wholeDisk(let identifier, _): try system.ejectWholeDisk(identifier)
        case .volume(let volume): try system.ejectVolume(volume)
        }
    }

    private func diskMetadata(for volume: URL) -> DiskMetadata? {
        guard let info = system.diskInfo(for: volume) else {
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
}

private enum EjectTarget {
    case wholeDisk(identifier: String, volumes: [URL])
    case volume(URL)

    var volumes: [URL] {
        switch self {
        case .wholeDisk(_, let volumes):
            return volumes
        case .volume(let volume):
            return [volume]
        }
    }

    var displayName: String {
        volumes.map(\.lastPathComponent).sorted().joined(separator: ", ")
    }
}

private struct DiskMetadata {
    let wholeDiskIdentifier: String
    let cameraGroupingKeys: Set<String>
}
