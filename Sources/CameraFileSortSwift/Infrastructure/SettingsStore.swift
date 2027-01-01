import Foundation

enum SettingsStore {
    private static let settingsKey = "CameraFileSortSwift.Settings"
    private static let defaultRootKey = "CameraFileSortSwift.DefaultRoot"

    static var defaultRoot: String? {
        get { UserDefaults.standard.string(forKey: defaultRootKey) }
        set { UserDefaults.standard.set(newValue, forKey: defaultRootKey) }
    }

    static func load() -> AppSettings {
        var settings = AppSettings.default
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = saved
            migrate(&settings)
        }
        settings.destinationRoot = defaultRoot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return settings
    }

    static func save(_ settings: inout AppSettings) {
        migrate(&settings)
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private static func migrate(_ settings: inout AppSettings) {
        let defaults = AppSettings.default
        settings.photoExtensions = mergedExtensions(settings.photoExtensions, defaults.photoExtensions)
        settings.videoExtensions = mergedExtensions(settings.videoExtensions, defaults.videoExtensions)
        settings.includePaths = mergedPaths(settings.includePaths, defaults.includePaths)
    }

    private static func mergedExtensions(_ saved: [String], _ defaults: [String]) -> [String] {
        mergeCaseInsensitive(saved, defaults).map { extensionName in
            extensionName.hasPrefix(".") ? extensionName : ".\(extensionName)"
        }
    }

    private static func mergedPaths(_ saved: [String], _ defaults: [String]) -> [String] {
        mergeCaseInsensitive(saved, defaults)
    }

    private static func mergeCaseInsensitive(_ saved: [String], _ defaults: [String]) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for value in saved + defaults {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard seen.insert(trimmed.lowercased()).inserted else { continue }
            merged.append(trimmed)
        }
        return merged
    }
}
