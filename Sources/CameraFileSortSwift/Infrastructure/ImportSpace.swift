import Foundation

struct DestinationCapacity {
    let volume: URL
    let available: Int64
    let caseSensitive: Bool

    // Date and device folders usually don't exist until the first transfer.
    static func read(_ directory: URL) throws -> DestinationCapacity {
        var parent = directory.standardizedFileURL
        while !FileManager.default.fileExists(atPath: parent.path) {
            let next = parent.deletingLastPathComponent()
            guard next != parent else { throw CocoaError(.fileNoSuchFile) }
            parent = next
        }
        parent = parent.resolvingSymlinksInPath()
        let values = try parent.resourceValues(forKeys: [.volumeURLKey, .volumeAvailableCapacityKey,
                                                         .volumeSupportsCaseSensitiveNamesKey])
        guard let volume = values.volume, let free = values.volumeAvailableCapacity else {
            throw CocoaError(.fileReadUnknown)
        }
        return DestinationCapacity(volume: volume, available: Int64(free),
                                   caseSensitive: values.volumeSupportsCaseSensitiveNames ?? true)
    }
}

struct SpaceShortfall: LocalizedError {
    let volume: URL
    let required: Int64
    let available: Int64

    var errorDescription: String? {
        let size = ByteCountFormatter()
        size.countStyle = .file
        let name = volume.path == "/" ? "the startup disk" : volume.lastPathComponent
        return "Not enough space on \(name). This import needs \(size.string(fromByteCount: required)), with \(size.string(fromByteCount: available)) available. Free up space or choose another destination."
    }
}

// Budget per filesystem, even when photo and video directories share a volume.
// Overwrites need room for a staged copy while the old file is still intact.
struct ImportSpaceBudget {
    private var volumes: [URL: SpaceShortfall] = [:]
    private var planned = Set<String>()

    mutating func reserve(bytes: Int64, on capacity: DestinationCapacity, skipTarget: URL?) {
        if let target = skipTarget {
            let key = capacity.caseSensitive ? target.path : target.path.lowercased()
            guard planned.insert(key).inserted else { return }
        }
        let total = (volumes[capacity.volume]?.required ?? 0).addingReportingOverflow(bytes)
        volumes[capacity.volume] = SpaceShortfall(volume: capacity.volume,
            required: total.overflow ? .max : total.partialValue, available: capacity.available)
    }

    var shortfall: SpaceShortfall? {
        volumes.values.first { $0.required > $0.available }
    }
}
