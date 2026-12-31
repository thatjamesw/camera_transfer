import AppKit
import Darwin
import Foundation

struct FileTransfer {
    let settings: AppSettings
    let cancellation: Progress
    let stageCopy: (URL, URL, @escaping (Int64) -> Void) throws -> Void

    func moveOrCopy(_ file: URL, to target: URL, onBytes: @escaping (Int64) -> Void) -> TransferOutcome {
        do {
            try DestinationValidator(settings: settings).validateOutput(target)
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
            try DestinationValidator(settings: settings).validateOutput(target)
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
            try DestinationValidator(settings: settings).validateOutput(target)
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
}

private final class CopyProgressObserver {
    let update: (Int64) -> Void
    init(_ update: @escaping (Int64) -> Void) { self.update = update }
}

private func fileSize(_ file: URL) -> Int64 {
    (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
}
