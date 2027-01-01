import AppKit
import Foundation

struct VolumeProperties {
    let isInternal: Bool
    let isRemovable: Bool
    let isEjectable: Bool
}

// All hardware operations live behind this boundary. Test implementations
// must provide every operation, including both ways of ejecting a device.
protocol VolumeSystem {
    func mountedVolumes() -> [URL]
    func exists(_ url: URL) -> Bool
    func resolvedPath(_ url: URL) -> String
    func properties(for volume: URL) throws -> VolumeProperties
    func diskInfo(for volume: URL) -> [String: Any]?
    func ejectVolume(_ volume: URL) throws
    func ejectWholeDisk(_ identifier: String) throws
}

struct MacVolumeSystem: VolumeSystem {
    func mountedVolumes() -> [URL] { CameraScanner.mountedRemovableVolumes() }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func resolvedPath(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    func properties(for volume: URL) throws -> VolumeProperties {
        let values = try volume.resourceValues(forKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey])
        return VolumeProperties(isInternal: values.volumeIsInternal == true,
                                isRemovable: values.volumeIsRemovable == true,
                                isEjectable: values.volumeIsEjectable == true)
    }

    func ejectVolume(_ volume: URL) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
    }

    func diskInfo(for volume: URL) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["info", "-plist", volume.path]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        let outputData: Data
        do {
            try process.run()
            outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        guard let plist = try? PropertyListSerialization.propertyList(from: outputData, options: [], format: nil),
              let info = plist as? [String: Any] else {
            return nil
        }
        return info
    }

    func ejectWholeDisk(_ identifier: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["eject", identifier]

        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }

        try process.run()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "CameraFileSortSwift.Eject", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "diskutil failed to eject the device."
            ])
        }
    }
}
