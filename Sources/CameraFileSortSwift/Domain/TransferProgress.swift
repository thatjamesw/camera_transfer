import Foundation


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
