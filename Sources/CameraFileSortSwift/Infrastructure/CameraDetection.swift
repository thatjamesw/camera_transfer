import DiskArbitration
import Foundation
import ImageIO
import IOKit

struct CameraIdentity: Equatable {
    let volumeID: String?
    let models: [String]

    // Search only this volume's ancestors. Both slots of a USB camera share
    // the same product name even when their storage model is just "DSC".
    private static func usbProduct(for disk: DADisk) -> String? {
        let media = DADiskCopyIOMedia(disk)
        guard media != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(media) }
        return IORegistryEntrySearchCFProperty(
            media, kIOServicePlane, "USB Product Name" as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        ) as? String
    }

    static func read(_ volume: URL, settings: AppSettings) -> CameraIdentity {
        let uuid = try? volume.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        var models = [volume.lastPathComponent]
        if let session = DASessionCreate(nil),
           let disk = DADiskCreateFromVolumePath(nil, session, volume as CFURL) {
            if let product = usbProduct(for: disk) {
                let camera = CameraIdentity(volumeID: uuid, models: [product])
                if camera.match(in: settings) != nil { return camera }
            }
            if let info = DADiskCopyDescription(disk) as? [String: Any],
               let model = info[kDADiskDescriptionDeviceModelKey as String] as? String {
                models.append(model)
                if let vendor = info[kDADiskDescriptionDeviceVendorKey as String] as? String {
                    models.append(vendor + " " + model)
                }
            }
        }

        models += photoModels(on: volume, settings: settings)
        return CameraIdentity(volumeID: uuid, models: models)
    }

    private static func photoModels(on volume: URL, settings: AppSettings) -> [String] {
        var models: [String] = []
        let photoExtensions = Set(settings.photoExtensions.map { $0.lowercased() })
        // Limit card I/O on mount. ImageIO reads properties without decoding pixels.
        let dcim = volume.appendingPathComponent("DCIM")
        if (try? dcim.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
           let files = FileManager.default.enumerator(at: dcim, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            var attempts = 0
            for case let file as URL in files.prefix(256) {
                guard photoExtensions.contains("." + file.pathExtension.lowercased()),
                      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink == false else { continue }
                attempts += 1
                if let image = CGImageSourceCreateWithURL(file as CFURL, nil),
                   let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any],
                   let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
                   let model = tiff[kCGImagePropertyTIFFModel as String] as? String {
                    models.append(model)
                    if let make = tiff[kCGImagePropertyTIFFMake as String] as? String {
                        models.append(make + " " + model)
                    }
                }
                if attempts == 4 { break }
            }
        }
        return models
    }

    private static func key(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "α", with: "a").filter { $0.isLetter || $0.isNumber }
    }

    private static let aliases: [ImportTarget: Set<String>] = [
        .sonyA1II: ["ilce1m2", "sonyilce1m2", "a1ii", "sonyalpha1ii"],
        .djiAvata2: ["avata2", "fc8485", "djifc8485"],
        .djiMini5Pro: ["mini5pro", "fc9313", "djifc9313"],
        .djiPocket4Pro: ["pocket4pro", "osmopocket4pro", "djiosmopocket4pro"]
    ]

    func match(in settings: AppSettings) -> String? {
        if let volumeID, let saved = settings.cardDevices?[volumeID],
           settings.availableDevices.contains(where: { $0.id == saved }) { return saved }
        let keys = Set(models.map(Self.key)).subtracting(["", "sony", "dji", "untitled", "noname", "misc"])
        let matches = settings.availableDevices.filter { device in
            var names = [Self.key(device.name)]
            if let target = ImportTarget(rawValue: device.id) {
                names.append(Self.key(target.rawValue))
                names += Self.aliases[target] ?? []
            }
            return !keys.isDisjoint(with: names)
        }
        return matches.count == 1 ? matches[0].id : nil
    }

    static func selection(for sources: Set<URL>, identities: [URL: CameraIdentity], settings: AppSettings) -> String? {
        let matches = sources.compactMap { identities[$0]?.match(in: settings) }
        guard matches.count == sources.count, Set(matches).count == 1 else { return nil }
        return matches.first
    }
}
