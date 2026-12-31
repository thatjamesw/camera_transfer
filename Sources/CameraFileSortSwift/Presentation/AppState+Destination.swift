import AppKit

extension AppState {
    func setDefaultRoot() {
        guard !isImporting else { return }
        let trimmed = (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard !trimmed.isEmpty else { return }
        settings.destinationRoot = trimmed
        guard validateDestination(createIfMissing: true, allowCreatablePath: true) else {
            alert = AppAlert(title: "Invalid path", message: "Please choose a valid destination folder.")
            return
        }
        SettingsStore.defaultRoot = trimmed
        refreshDefaultRootState()
        saveSettings()
    }

    func useDefaultRoot() {
        guard !isImporting else { return }
        settings.destinationRoot = SettingsStore.defaultRoot ?? ""
        destinationRootDidChange()
    }

    func clearDefaultRoot() {
        SettingsStore.defaultRoot = nil
        refreshDefaultRootState()
    }

    func saveSettings() {
        SettingsStore.save(&settings)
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
        SettingsStore.defaultRoot = settings.destinationRoot
        refreshDefaultRootState()
        saveSettings()
    }

    func destinationRootDidChange() {
        refreshDefaultRootState()
        destinationValid = validateDestination(allowCreatablePath: true)
    }

    func importDatePreview() -> String {
        DestinationPlanner(settings: settings).previewDate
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

    func refreshDefaultRootState() {
        let savedDefaultRoot = SettingsStore.defaultRoot?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        hasDefaultRoot = savedDefaultRoot?.isEmpty == false
        isCurrentDefaultRoot = hasDefaultRoot && savedDefaultRoot == trimmed
    }
}
