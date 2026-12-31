import Foundation

struct DestinationPlanner {
    let settings: AppSettings
    let importDate: Date
    private let formatter: DateFormatter

    init(settings: AppSettings, importDate: Date = Date()) {
        self.settings = settings
        self.importDate = importDate
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = settings.importDateFormat
        self.formatter = formatter
    }

    var previewDate: String {
        switch settings.dateSource {
        case .none: return ""
        case .fileDate: return "FILE_DATE"
        case .importDate: return formatter.string(from: importDate)
        }
    }

    var previewPaths: [String] {
        let types: [MediaType] = settings.destinationMode == .same ? [.photo] : [.photo, .video]
        return types.map { type in
            let folder = settings.targetRoot.appendingPathComponent(destinationFolderName(for: type))
            return previewDate.isEmpty ? folder.path : folder.appendingPathComponent(previewDate).path
        }
    }

    func destinationDir(type: MediaType, fileDate: Date? = nil) -> URL {
        let base = settings.targetRoot.appendingPathComponent(destinationFolderName(for: type))
        guard settings.dateSource != .none else { return base }
        let date = settings.dateSource == .fileDate ? fileDate ?? importDate : importDate
        return base.appendingPathComponent(formatter.string(from: date))
    }

    func destinationFolderName(for type: MediaType) -> String {
        switch settings.destinationMode {
        case .separate:
            return type.rawValue
        case .same:
            return settings.sameFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "media"
                : settings.sameFolderName
        case .custom:
            if type == .photo {
                return settings.photoFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "photo"
                    : settings.photoFolderName
            }
            return settings.videoFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "video"
                : settings.videoFolderName
        }
    }
}
