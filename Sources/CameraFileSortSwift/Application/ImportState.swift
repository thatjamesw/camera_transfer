import Foundation

// Transfers are deliberately serial: bounded memory and predictable writes to camera cards.
final class ImportState {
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
