import Foundation

/// Read-only planning operations. A directory entry can exist even if its symlink target does not.
struct ImportFileQueries {
    var entryExists: (URL) -> Bool = { (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil }
    var fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    var size: (URL) -> Int? = { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
}
