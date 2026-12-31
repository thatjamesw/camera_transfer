import AppKit
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var settings: AppSettings
    @Published var detectedCards: [URL] = []
    @Published var selectedCards: Set<URL> = [] {
        didSet {
            if oldValue != selectedCards { selectDetectedDevice() }
        }
    }
    @Published private var identities: [URL: CameraIdentity] = [:]

    var detectedDevice: ImportDevice? {
        guard let id = CameraIdentity.selection(for: selectedCards, identities: identities, settings: settings) else { return nil }
        return settings.availableDevices.first { $0.id == id }
    }

    var detectionMessage: String {
        if let device = detectedDevice {
            return device.id == settings.activeDeviceID ? "Detected " + device.name : "Detected " + device.name + " · Scan to switch"
        }
        return selectedCards.contains { identities[$0] != nil }
            ? "No single camera match. Check the profile."
            : "Applies to all selected cards and folders."
    }

    var singleCardID: String? {
        guard selectedCards.count == 1, let card = selectedCards.first else { return nil }
        return identities[card]?.volumeID
    }

    func rememberDevice(_ remember: Bool) {
        guard let id = singleCardID else { return }
        var saved = settings.cardDevices ?? [:]
        saved[id] = remember ? settings.activeDeviceID : nil
        settings.cardDevices = saved
        saveSettings()
    }

    private func selectDetectedDevice() {
        guard !isImporting, !isScanning, !selectedCards.isEmpty else { return }
        guard let device = detectedDevice, device.id != settings.activeDeviceID else { return }
        settings.activeDeviceID = device.id
        saveSettings()
        statusMessage = "Selected " + settings.selectedDevice.name
    }
    @Published private(set) var isImporting = false
    @Published private(set) var isCancelling = false
    @Published private(set) var importCancelled = false
    private var cancellation = Progress(totalUnitCount: 1)
    @Published var isScanning = false
    @Published var statusMessage = "Ready"
    @Published var alert: AppAlert? = nil
    @Published var transferProgress = TransferProgress()
    @Published var overallProgress: Double = 0
    @Published var cardProgress: Double = 0
    @Published var currentCardName: String = ""
    @Published var currentFileName: String = ""
    @Published var destinationValid: Bool = true
    @Published var lastScanSummary: String = "Not scanned"
    @Published var processedCount: Int = 0
    @Published var totalCount: Int = 0
    @Published var importReport: ImportReport?
    @Published var importHadErrors = false
    @Published var lastImportReport: String? = nil

    private static let settingsKey = "CameraFileSortSwift.Settings"
    private static let defaultRootKey = "CameraFileSortSwift.DefaultRoot"
    private var manualSources: [URL] = []
    private var workspaceObserverTokens: [NSObjectProtocol] = []
    @Published var hasDefaultRoot: Bool = false
    @Published var isCurrentDefaultRoot: Bool = false

    init() {
        let savedDefaultRoot = UserDefaults.standard.string(forKey: Self.defaultRootKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
            migrateSavedSettings()
            settings.destinationRoot = effectiveDefaultRoot(savedDefaultRoot: savedDefaultRoot)
        } else {
            settings = .default
            settings.destinationRoot = effectiveDefaultRoot(savedDefaultRoot: savedDefaultRoot)
        }
        refreshDefaultRootState()
        destinationValid = validateDestination(allowCreatablePath: true)
        refreshCards()
        startMonitoringVolumes()
    }

    deinit {
        for token in workspaceObserverTokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
    }

    func setDefaultRoot() {
        guard !isImporting else { return }
        let trimmed = (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !trimmed.isEmpty else { return }
        settings.destinationRoot = trimmed
        guard validateDestination(createIfMissing: true, allowCreatablePath: true) else {
            alert = AppAlert(title: "Invalid path", message: "Please choose a valid destination folder.")
            return
        }
        UserDefaults.standard.set(trimmed, forKey: Self.defaultRootKey)
        refreshDefaultRootState()
        saveSettings()
    }

    func useDefaultRoot() {
        guard !isImporting else { return }
        settings.destinationRoot = UserDefaults.standard.string(forKey: Self.defaultRootKey) ?? ""
        destinationRootDidChange()
    }

    func clearDefaultRoot() {
        UserDefaults.standard.removeObject(forKey: Self.defaultRootKey)
        refreshDefaultRootState()
    }

    func saveSettings() {
        migrateSavedSettings()
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    func resetDefaults() {
        guard !isImporting else { return }
        settings = .default
        useDefaultRoot()
        saveSettings()
    }

    func resetDestinationDefaults() {
        guard !isImporting else { return }
        let def = AppSettings.default
        clearDefaultRoot()
        settings.destinationRoot = ""
        settings.target = nil
        settings.useDateFolder = def.useDateFolder
        settings.importDateFormat = def.importDateFormat
        settings.destinationMode = def.destinationMode
        settings.sameFolderName = def.sameFolderName
        settings.photoFolderName = def.photoFolderName
        settings.videoFolderName = def.videoFolderName
        settings.dateSource = def.dateSource
        refreshDefaultRootState()
        destinationValid = validateDestination(allowCreatablePath: true)
        saveSettings()
    }

    func resetTransferDefaults() {
        guard !isImporting else { return }
        let def = AppSettings.default
        settings.mediaSelection = def.mediaSelection
        settings.action = def.action
        settings.duplicatePolicy = def.duplicatePolicy
        settings.ejectAfter = def.ejectAfter
        saveSettings()
    }

    func chooseDestination() {
        guard !isImporting else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose your import folder"
        panel.message = "Device folders will be created inside this folder. Your choice is remembered."
        panel.prompt = "Use folder"
        if !settings.destinationRoot.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: settings.destinationRoot)
        }
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            rememberImportFolder(url)
        }
    }

    func rememberImportFolder(_ url: URL) {
        guard !isImporting else { return }
        let previousRoot = settings.destinationRoot
        settings.destinationRoot = url.standardizedFileURL.path
        guard validateDestination(allowCreatablePath: true) else {
            settings.destinationRoot = previousRoot
            destinationRootDidChange()
            alert = AppAlert(title: "Folder unavailable", message: "Choose a writable import folder.")
            return
        }
        UserDefaults.standard.set(settings.destinationRoot, forKey: Self.defaultRootKey)
        refreshDefaultRootState()
        saveSettings()
    }

    func chooseSource() {
        guard !isImporting else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose source drive or folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        if panel.runModal() == .OK {
            manualSources.append(contentsOf: panel.urls)
            rebuildSources(selectAll: true)
        }
    }

    func destinationRootDidChange() {
        refreshDefaultRootState()
        destinationValid = validateDestination(allowCreatablePath: true)
    }

    func refreshCards(redetect: Bool = false) {
        guard !isImporting else { return }
        rebuildSources(selectAll: true, redetect: redetect)
    }

    func scanMediaCounts() {
        guard !isImporting, !isScanning else { return }
        let sources = selectedCards.sorted { $0.path < $1.path }
        guard !sources.isEmpty else {
            alert = AppAlert(title: "No cards selected", message: "Please select at least one card.")
            return
        }
        statusMessage = "Scanning media..."
        isScanning = true
        let settings = settings
        let mountedSources = sources.filter { identities[$0] != nil }
        let generation = sourceRefreshGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let importer = Importer(settings: settings)
            let (photoCount, videoCount, errors) = importer.mediaCounts(sources)
            let refreshed = Dictionary(uniqueKeysWithValues: mountedSources.map {
                ($0, CameraIdentity.read($0, settings: settings))
            })
            let summary = "Photos: \(photoCount)  Videos: \(videoCount)"
            DispatchQueue.main.async {
                self.isScanning = false
                if generation == self.sourceRefreshGeneration {
                    self.identities.merge(refreshed) { _, latest in latest }
                }
                self.selectDetectedDevice()
                guard self.selectedCards == Set(sources) else {
                    self.lastScanSummary = "Sources changed. Scan again."
                    self.statusMessage = "Ready"
                    return
                }
                self.lastScanSummary = errors.isEmpty ? summary : "Scan incomplete"
                self.statusMessage = errors.isEmpty ? "Ready" : "Scan failed"
                if !errors.isEmpty {
                    self.alert = AppAlert(title: "Cannot scan all files", message: errors.prefix(6).joined(separator: "\n"))
                }
            }
        }
    }

    var canCancelImport: Bool { isImporting && !isCancelling && overallProgress < 1 }

    func cancelImport() {
        guard canCancelImport else { return }
        cancellation.cancel()
        isCancelling = true
        statusMessage = "Cancelling…"
        if alert?.buttons.isEmpty == false {
            alert = nil
            finishImport(TransferResult(cancelled: true), settings: settings, duration: .zero)
        }
    }

    func startImport() {
        guard !isImporting, !isScanning else { return }
        let sources = selectedCards.sorted { $0.path < $1.path }
        guard !sources.isEmpty else {
            alert = AppAlert(title: "No cards selected", message: "Please select at least one card.")
            return
        }
        if let error = settings.destinationConfigurationError {
            alert = AppAlert(title: "Invalid import settings", message: error)
            return
        }
        guard validateDestination(allowCreatablePath: true) else {
            alert = AppAlert(
                title: "Destination invalid",
                message: "Please choose a valid destination folder."
            )
            return
        }

        let target = settings.targetRoot.resolvingSymlinksInPath().standardizedFileURL.path
        guard !sources.contains(where: {
            let source = $0.resolvingSymlinksInPath().standardizedFileURL.path
            return target == source || target.hasPrefix(source + "/") || source.hasPrefix(target + "/")
        }) else {
            alert = AppAlert(title: "Overlapping folders", message: "Choose a destination outside the selected source folders.")
            return
        }
        let settings = settings
        cancellation = Progress(totalUnitCount: 1)
        let token = cancellation
        importCancelled = false
        isImporting = true
        importHadErrors = false
        statusMessage = "Scanning files..."
        overallProgress = 0
        transferProgress = TransferProgress()
        cardProgress = 0
        currentCardName = ""
        currentFileName = ""
        processedCount = 0
        totalCount = 0

        DispatchQueue.global(qos: .userInitiated).async {
            let importer = Importer(settings: settings, cancellation: token)
            let scans = importer.scanSources(sources)
            let (totalFiles, needsPrompt) = importer.importSummary(scans: scans)

            DispatchQueue.main.async {
                if token.isCancelled {
                    self.finishImport(TransferResult(cancelled: true), settings: settings, duration: .zero)
                    return
                }
                let errors = scans.flatMap(\.errors)
                if !errors.isEmpty {
                    self.isImporting = false
                    self.importHadErrors = true
                    self.statusMessage = "Scan failed"
                    self.lastImportReport = TransferResult(failed: errors.count, transferFailures: errors).report(action: settings.action)
                    self.alert = AppAlert(title: "Cannot scan all files", message: errors.prefix(6).joined(separator: "\n"))
                    return
                }
                if totalFiles == 0 {
                    self.isImporting = false
                    self.statusMessage = "No media found."
                    self.alert = AppAlert(title: "No media found", message: "No matching files were found on the selected cards.")
                    return
                }
                self.totalCount = totalFiles
                if needsPrompt {
                    self.alert = AppAlert(
                        title: "Duplicates detected",
                        message: "How should duplicates be handled?",
                        buttons: [
                            .init(title: "Skip", policy: .skip),
                            .init(title: "Keep both", policy: .keepBoth),
                            .init(title: "Overwrite", policy: .overwrite)
                        ],
                        onSelect: { policy in
                            self.alert = nil
                            self.runImport(with: policy, scans: scans, settings: settings, importDate: importer.importDate)
                        }
                    )
                } else {
                    self.runImport(with: settings.duplicatePolicy, scans: scans, settings: settings, importDate: importer.importDate)
                }
            }
        }
    }

    private func runImport(with policy: DuplicatePolicy, scans: [SourceScan], settings: AppSettings, importDate: Date) {
        statusMessage = "Checking disk space…"
        let token = cancellation

        DispatchQueue.global(qos: .userInitiated).async {
            var mutableSettings = settings
            mutableSettings.duplicatePolicy = policy
            let importer = Importer(settings: mutableSettings, importDate: importDate, cancellation: token)
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Importing camera media")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var lastProgress = Date.distantPast
            let start = ContinuousClock.now
            let result = importer.runImport(scans: scans) { update in
                let now = Date()
                guard now.timeIntervalSince(lastProgress) >= 0.1 || update.overallProgress == 1 else { return }
                lastProgress = now
                DispatchQueue.main.async {
                    if !self.isCancelling && self.currentCardName.isEmpty { self.statusMessage = "Importing…" }
                    if update.overallProgress == 1 && !self.isCancelling { self.statusMessage = "Finishing…" }
                    self.currentCardName = update.currentCard
                    self.currentFileName = update.currentFile
                    self.cardProgress = update.cardProgress
                    self.transferProgress = update.transfer
                    self.overallProgress = update.overallProgress
                    self.processedCount = update.overallIndex
                }
            }

            let duration = start.duration(to: .now)
            DispatchQueue.main.async {
                self.finishImport(result, settings: settings, duration: duration)
            }
        }
    }

    private func finishImport(_ result: TransferResult, settings: AppSettings, duration: Duration) {
        let report = ImportReport(device: settings.selectedDevice.name, destination: settings.targetRoot,
                                  action: settings.action, duration: duration, result: result)
        isImporting = false
        isCancelling = false
        importCancelled = result.cancelled
        importHadErrors = report.hasIssues
        lastImportReport = "Destination: \(report.destination.path)\n\n" + result.report(action: settings.action)
        statusMessage = report.title
        if let message = result.preflightError {
            alert = AppAlert(title: report.title, message: result.transferFailures.first ?? message)
            return
        }
        processedCount = result.copied + result.skipped + result.failed
        if result.cancelled {
            currentFileName = ""
            overallProgress = totalCount > 0 ? Double(processedCount) / Double(totalCount) : 0
        } else {
            overallProgress = 1
            cardProgress = 1
            refreshCards()
        }
        importReport = report
    }

    func importDatePreview() -> String {
        if settings.dateSource == .none {
            return ""
        }
        if settings.dateSource == .fileDate {
            return "FILE_DATE"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = normalizedDatePattern(settings.importDateFormat)
        return formatter.string(from: Date())
    }

    func destinationPreview() -> String {
        let date = importDatePreview()
        let dateSuffix = date.isEmpty ? "" : "/\(date)"
        let root = settings.targetRoot.path
        switch settings.destinationMode {
        case .separate:
            return "\(root)/photo\(dateSuffix)  and  \(root)/video\(dateSuffix)"
        case .same:
            let folder = settings.sameFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "media"
                : settings.sameFolderName
            return "\(root)/\(folder)\(dateSuffix)"
        case .custom:
            let photoFolder = settings.photoFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "photo"
                : settings.photoFolderName
            let videoFolder = settings.videoFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "video"
                : settings.videoFolderName
            return "\(root)/\(photoFolder)\(dateSuffix)  and  \(root)/\(videoFolder)\(dateSuffix)"
        }
    }

    func openDestination() {
        guard !isImporting else { return }
        let trimmed = (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !trimmed.isEmpty else { return }
        guard validateDestination(createIfMissing: true, allowCreatablePath: true) else { return }
        let url = settings.targetRoot
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        } catch {
            alert = AppAlert(title: "Cannot open destination", message: error.localizedDescription)
        }
    }

    private func normalizedDatePattern(_ pattern: String) -> String {
        return pattern.replacingOccurrences(of: "m", with: "M")
    }

    private func migrateSavedSettings() {
        let defaults = AppSettings.default
        settings.photoExtensions = mergedExtensions(settings.photoExtensions, defaults.photoExtensions)
        settings.videoExtensions = mergedExtensions(settings.videoExtensions, defaults.videoExtensions)
        settings.includePaths = mergedPaths(settings.includePaths, defaults.includePaths)
    }

    private func mergedExtensions(_ saved: [String], _ defaults: [String]) -> [String] {
        mergeCaseInsensitive(saved, defaults).map { extensionName in
            extensionName.hasPrefix(".") ? extensionName : ".\(extensionName)"
        }
    }

    private func mergedPaths(_ saved: [String], _ defaults: [String]) -> [String] {
        mergeCaseInsensitive(saved, defaults)
    }

    private func mergeCaseInsensitive(_ saved: [String], _ defaults: [String]) -> [String] {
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

    @discardableResult
    func validateDestination(createIfMissing: Bool = false, allowCreatablePath: Bool = false) -> Bool {
        let trimmed = (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !trimmed.isEmpty else {
            destinationValid = false
            return false
        }
        let url = URL(fileURLWithPath: trimmed)
        let components = url.pathComponents
        if components.count > 2, components[1] == "Volumes",
           !FileManager.default.fileExists(atPath: "/Volumes/" + components[2]) {
            destinationValid = false
            return false
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            destinationValid = isDir.boolValue && FileManager.default.isWritableFile(atPath: url.path)
            return destinationValid
        }
        if !createIfMissing, allowCreatablePath, destinationParentExists(for: url) {
            destinationValid = true
            return true
        }
        if createIfMissing {
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                destinationValid = true
                return true
            } catch {
                destinationValid = false
                return false
            }
        }
        destinationValid = false
        return false
    }

    private func effectiveDefaultRoot(savedDefaultRoot: String? = nil) -> String {
        if let savedDefaultRoot, !savedDefaultRoot.isEmpty {
            return savedDefaultRoot
        }
        return ""
    }

    private func destinationParentExists(for url: URL) -> Bool {
        var current = url.deletingLastPathComponent()
        while current.path != url.path {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: current.path, isDirectory: &isDirectory) {
                return isDirectory.boolValue && FileManager.default.isWritableFile(atPath: current.path)
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            current = parent
        }
        return false
    }

    private func refreshDefaultRootState() {
        let savedDefaultRoot = UserDefaults.standard.string(forKey: Self.defaultRootKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        hasDefaultRoot = savedDefaultRoot?.isEmpty == false
        isCurrentDefaultRoot = hasDefaultRoot && savedDefaultRoot == trimmed
    }

    private func startMonitoringVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        let notifications: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification
        ]

        workspaceObserverTokens = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated { self?.handleVolumeEvent(notification) }
            }
        }
    }

    private func handleVolumeEvent(_ notification: Notification) {
        let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        let volumeName = notification.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String
        rebuildSources(selectAll: false, autoSelectNewSources: true)
        // A second slot can mount before its USB parent is available.
        if notification.name == NSWorkspace.didMountNotification {
            let generation = sourceRefreshGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.sourceRefreshGeneration == generation, !self.isImporting,
                      self.detectedDevice == nil else { return }
                self.rebuildSources(selectAll: false, autoSelectNewSources: true, redetect: true)
            }
        }

        guard !isImporting else { return }
        destinationRootDidChange()
        switch notification.name {
        case NSWorkspace.didMountNotification:
            statusMessage = "Mounted \(volumeName ?? volumeURL?.lastPathComponent ?? "volume")"
        case NSWorkspace.didUnmountNotification:
            statusMessage = "Unmounted \(volumeName ?? volumeURL?.lastPathComponent ?? "volume")"
        case NSWorkspace.didRenameVolumeNotification:
            statusMessage = "Updated \(volumeName ?? volumeURL?.lastPathComponent ?? "volume")"
        default:
            break
        }
    }

    private var sourceRefreshGeneration = 0

    private func rebuildSources(selectAll: Bool, autoSelectNewSources: Bool = false, redetect: Bool = false) {
        sourceRefreshGeneration += 1
        let generation = sourceRefreshGeneration
        let paths = settings.includePaths
        let manual = manualSources
        let detectionSettings = settings
        DispatchQueue.global(qos: .utility).async {
            let detected = CameraScanner.detectCards(includePaths: paths)
            let identities = Dictionary(uniqueKeysWithValues: detected.map {
                ($0, CameraIdentity.read($0, settings: detectionSettings))
            })
            let existing = manual.filter { FileManager.default.fileExists(atPath: $0.path) }
            var seen = Set<String>()
            let unique = (detected + existing).filter { seen.insert($0.standardizedFileURL.path).inserted }
            DispatchQueue.main.async {
                guard generation == self.sourceRefreshGeneration else { return }
                let previousDetected = Set(self.detectedCards.map(\.path))
                let previousSelected = Set(self.selectedCards.map(\.path))
                self.manualSources = existing
                let changed = self.selectedCards.contains { self.identities[$0] != identities[$0] }
                self.identities = identities
                self.detectedCards = unique
                if selectAll {
                    self.selectedCards = Set(unique)
                } else {
                    self.selectedCards = Set(unique.filter {
                        previousSelected.contains($0.path) ||
                        (autoSelectNewSources && !previousDetected.contains($0.path))
                    })
                }
                if (redetect || changed) && previousSelected == Set(self.selectedCards.map(\.path)) {
                    self.selectDetectedDevice()
                }
            }
        }
    }

}

struct AppAlert: Identifiable {
    struct ButtonAction {
        let title: String
        let policy: DuplicatePolicy
    }

    let id = UUID()
    let title: String
    let message: String
    var buttons: [ButtonAction] = []
    var onSelect: ((DuplicatePolicy) -> Void)? = nil
}
