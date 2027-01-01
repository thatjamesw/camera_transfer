import Foundation

struct CameraScanner {
    static func detectCards(includePaths: [String]) -> [URL] {
        mountedRemovableVolumes().filter { url in
            for rel in includePaths {
                let candidate = url.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return true
                }
            }
            return false
        }
    }

    static func mountedRemovableVolumes() -> [URL] {
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(at: volumesURL, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { url in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                return false
            }
            return !shouldExcludeVolume(url)
        }
    }

    private static func shouldExcludeVolume(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.contains("macintosh hd") {
            return true
        }
        let keys: Set<URLResourceKey> = [
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey
        ]
        let values = try? url.resourceValues(forKeys: keys)
        if values?.volumeIsInternal == true {
            return true
        }
        let removable = values?.volumeIsRemovable == true
        let ejectable = values?.volumeIsEjectable == true
        if !(removable || ejectable) {
            return true
        }
        return false
    }
}

private final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

struct MediaScanner {
    let settings: AppSettings
    let cancellation: Progress

    private static let sidecars: Set<String> = [
        ".aae", ".bim", ".cpi", ".dop", ".lrf", ".lrv", ".mpl", ".pp3",
        ".rpp", ".srt", ".thm", ".wav", ".xmp", ".xml"
    ]

    func mediaCounts(_ sources: [URL]) -> (photos: Int, videos: Int, errors: [String]) {
        let scans = scanSources(sources, countsOnly: true)
        return (scans.reduce(0) { $0 + $1.photoFiles.count },
                scans.reduce(0) { $0 + $1.videoFiles.count },
                scans.flatMap(\.errors))
    }

    func scanSources(_ sources: [URL]) -> [SourceScan] {
        scanSources(sources, countsOnly: false)
    }

    private func scanSources(_ sources: [URL], countsOnly: Bool) -> [SourceScan] {
        guard !cancellation.isCancelled else { return [] }
        let scanCount = sources.count
        guard scanCount > 0 else { return [] }

        let photos = Set(settings.photoExtensions.map(normalizedExtension))
        let videos = Set(settings.videoExtensions.map(normalizedExtension)).subtracting(photos)
        let companions = Self.sidecars.subtracting(photos).subtracting(videos)
        let includePhotos = shouldInclude(.photo)
        let includeVideos = shouldInclude(.video)
        let results = (0..<scanCount).map { _ in Locked<SourceScan?>(nil) }
        DispatchQueue.concurrentPerform(iterations: scanCount) { index in
            let source = sources[index]
            var scanErrors: [String] = []
            var photoFiles: [URL] = []
            var videoFiles: [URL] = []
            var companionFiles: [URL] = []
            enumerateFiles(in: source, countsOnly: countsOnly, errors: &scanErrors) { file in
                let ext = file.pathExtensionWithDot.lowercased()
                if includePhotos && photos.contains(ext) { photoFiles.append(file) }
                else if includeVideos && videos.contains(ext) { videoFiles.append(file) }
                else if !countsOnly && companions.contains(ext) { companionFiles.append(file) }
            }
            // Only transfers need stable ordering. Sidecars are sorted within their group.
            if !countsOnly && !cancellation.isCancelled {
                photoFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                videoFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            }
            let scan = SourceScan(
                source: source,
                photoFiles: photoFiles,
                videoFiles: videoFiles,
                errors: scanErrors,
                companionFiles: companionFiles
            )
            results[index].withLock { $0 = scan }
        }

        return deduplicatedScans(results.compactMap { $0.withLock { $0 } })
    }

    private func enumerateFiles(in source: URL, countsOnly: Bool, errors: inout [String], visit: (URL) -> Void) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue, FileManager.default.isReadableFile(atPath: source.path) else {
            errors.append("Cannot read source: " + source.path)
            return
        }
        var keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        if !countsOnly { keys.append(.fileSizeKey) }
        if !countsOnly && settings.dateSource == .fileDate { keys += [.creationDateKey, .contentModificationDateKey] }
        let failures = Locked<[String]>([])
        guard let enumerator = FileManager.default.enumerator(
            at: source.resolvingSymlinksInPath(),
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                failures.withLock { $0.append(url.path + ": " + error.localizedDescription) }
                return true
            }
        ) else {
            errors.append("Cannot enumerate source: " + source.path)
            return
        }

        for case let url as URL in enumerator {
            if cancellation.isCancelled { break }
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true {
                    visit(url)
                }
            } catch {
                errors.append(url.path + ": " + error.localizedDescription)
            }
        }
        errors.append(contentsOf: failures.withLock { $0 })
    }

    func deduplicatedScans(_ scans: [SourceScan]) -> [SourceScan] {
        var seenFiles = Set<String>()
        return scans.compactMap { scan in
            let photoFiles = uniqueMediaFiles(scan.photoFiles, seenFiles: &seenFiles)
            let videoFiles = uniqueMediaFiles(scan.videoFiles, seenFiles: &seenFiles)
            guard !photoFiles.isEmpty || !videoFiles.isEmpty || !scan.errors.isEmpty else {
                return nil
            }
            return SourceScan(
                source: scan.source,
                photoFiles: photoFiles,
                videoFiles: videoFiles,
                errors: scan.errors,
                companionFiles: scan.companionFiles
            )
        }
    }

    private func uniqueMediaFiles(_ files: [URL], seenFiles: inout Set<String>) -> [URL] {
        files.filter { file in
            !cancellation.isCancelled && seenFiles.insert(mediaIdentity(for: file)).inserted
        }
    }

    func fileDate(for file: URL) -> Date? {
        let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate
    }

    func mediaIdentity(for file: URL) -> String {
        var info = stat()
        let path = file.standardizedFileURL.path
        if stat(path, &info) == 0 {
            return "file:\(info.st_dev):\(info.st_ino)"
        }
        return "path:\(path)"
    }

    private func normalizedExtension(_ ext: String) -> String {
        let trimmed = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix(".") ? trimmed : ".\(trimmed)"
    }

    func shouldInclude(_ type: MediaType) -> Bool {
        switch settings.mediaSelection {
        case .photo:
            return type == .photo
        case .video:
            return type == .video
        case .both:
            return type == .photo || type == .video
        }
    }
}

private extension URL {
    var pathExtensionWithDot: String {
        let ext = pathExtension
        if ext.isEmpty { return "" }
        return ".\(ext)"
    }
}
