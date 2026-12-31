import Foundation

struct SourceScan {
    let source: URL
    let photoFiles: [URL]
    let videoFiles: [URL]
    var errors: [String] = []
    let companionFiles: [URL]
}

enum MediaType: String {
    case photo
    case video
}

struct TransferEntry {
    let file: URL
    let size: Int?
    let dateReferenceFile: URL
    let directory: URL
}

enum DestinationResolution {
    case skip
    case transfer(URL)
}

enum TransferOutcome {
    case cancelled
    case success
    case failure(String)
}
