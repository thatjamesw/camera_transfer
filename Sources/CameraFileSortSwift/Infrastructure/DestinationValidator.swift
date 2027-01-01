import Foundation

func importError(_ message: String) -> NSError {
    NSError(domain: "CameraFileSortSwift.Import", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

struct DestinationValidator {
    let settings: AppSettings

    func validatePaths(sources: [URL]) throws {
        let target = settings.targetRoot.resolvingSymlinksInPath().standardizedFileURL.path
        for sourceURL in sources {
            let source = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
            if source == "/" || target == source || target.hasPrefix(source + "/") || source.hasPrefix(target + "/") {
                throw importError("Source and destination folders must not overlap.")
            }
        }
        try validateOutput(settings.targetRoot.appendingPathComponent("placeholder"))
    }

    func validateOutput(_ target: URL) throws {
        let configured = URL(fileURLWithPath: (settings.destinationRoot.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath)
        let components = configured.pathComponents
        if components.count > 2, components[1] == "Volumes",
           !FileManager.default.fileExists(atPath: "/Volumes/" + components[2]) {
            throw importError("Destination volume is not mounted.")
        }
        let base = configured
            .resolvingSymlinksInPath().standardizedFileURL
        let lexicalRoot = base.appendingPathComponent(settings.selectedDevice.folderName).standardizedFileURL
        let actualRoot = lexicalRoot.resolvingSymlinksInPath().standardizedFileURL
        guard actualRoot == lexicalRoot else { throw importError("The device folder must not be a symbolic link.") }
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.hasPrefix(actualRoot.path + "/") else {
            throw importError("Destination leaves the selected device folder.")
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
           attributes[.type] as? FileAttributeType != .typeRegular {
            throw importError("Destination is not a regular file.")
        }
    }
}
