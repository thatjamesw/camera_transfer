import Foundation

struct DuplicateDetector {
    let settings: AppSettings
    let cancellation: Progress
    let planner: DestinationPlanner

    func alreadyImported(_ file: URL, target: URL, previousImports: [String: [URL]]) -> Bool {
        guard let candidates = previousImports[file.lastPathComponent.lowercased()],
              !FileManager.default.fileExists(atPath: target.path) else { return false }
        return candidates.contains {
            !cancellation.isCancelled && $0.deletingLastPathComponent() != target.deletingLastPathComponent()
                && identicalContents(file, $0)
        }
    }

    func previousImportCandidates(for cards: [[TransferEntry]]) -> [String: [URL]] {
        guard settings.dateSource == .importDate else { return [:] }
        let filenames = Set(cards.joined().lazy.map { $0.file.lastPathComponent.lowercased() })
        let fm = FileManager.default
        var candidates: [String: [URL]] = [:]
        let folders = Set([planner.destinationFolderName(for: .photo), planner.destinationFolderName(for: .video)])
        for folder in folders {
            let root = settings.targetRoot.appendingPathComponent(folder)
            guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                  let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in enumerator {
                if cancellation.isCancelled { return [:] }
                guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true, filenames.contains(file.lastPathComponent.lowercased()),
                      (try? DestinationValidator(settings: settings).validateOutput(file)) != nil else { continue }
                candidates[file.lastPathComponent.lowercased(), default: []].append(file)
            }
        }
        return candidates
    }

    private func identicalContents(_ source: URL, _ existing: URL) -> Bool {
        // Metadata narrows candidates; only a complete, bounded-memory byte comparison
        // proves a match. Missing, unreadable, or changing files are never skipped.
        let fm = FileManager.default
        do {
            try DestinationValidator(settings: settings).validateOutput(existing)
            let sourceAttributes = try fm.attributesOfItem(atPath: source.path)
            let existingAttributes = try fm.attributesOfItem(atPath: existing.path)
            guard sourceAttributes[.type] as? FileAttributeType == .typeRegular,
                  existingAttributes[.type] as? FileAttributeType == .typeRegular,
                  sourceAttributes[.size] as? NSNumber == existingAttributes[.size] as? NSNumber else { return false }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let previous = try FileHandle(forReadingFrom: existing)
            defer { try? previous.close() }
            while true {
                if cancellation.isCancelled { return false }
                // FileHandle's autoreleased buffers must not accumulate across a video.
                let (matches, finished) = try autoreleasepool {
                    let left = try input.read(upToCount: 1024 * 1024) ?? Data()
                    let right = try previous.read(upToCount: 1024 * 1024) ?? Data()
                    return (left == right, left.isEmpty)
                }
                guard matches else { return false }
                if finished { break }
            }
            for (file, before) in [(source, sourceAttributes), (existing, existingAttributes)] {
                let after = try fm.attributesOfItem(atPath: file.path)
                for key: FileAttributeKey in [.size, .modificationDate, .systemFileNumber, .systemNumber, .type] {
                    guard let old = before[key] as? NSObject, let new = after[key] as? NSObject,
                          old == new else { return false }
                }
            }
            return true
        } catch {
            return false
        }
    }

    func keepBothTargets(for entries: [TransferEntry]) -> ([URL: URL], Int) {
        let groups = Dictionary(grouping: entries, by: { $0.dateReferenceFile.deletingPathExtension() })
        var seen = Set<URL>()
        var reserved = Set<String>()
        var targets: [URL: URL] = [:]
        var duplicateCount = 0
        // Use source order so the result is stable across imports.
        for entry in entries where seen.insert(entry.dateReferenceFile.deletingPathExtension()).inserted {
            let group = groups[entry.dateReferenceFile.deletingPathExtension()] ?? []
            var suffix = 0
            while true {
                if cancellation.isCancelled { return ([:], 0) }
                let candidates = group.map { member -> URL in
                    let directory = member.directory
                    let base = member.file.deletingPathExtension().lastPathComponent
                    let name = suffix == 0 ? base : "\(base)_\(suffix)"
                    return directory.appendingPathComponent(name).appendingPathExtension(member.file.pathExtension)
                }
                let collisions = candidates.filter {
                    reserved.contains($0.path.lowercased()) ||
                    (try? FileManager.default.attributesOfItem(atPath: $0.path)) != nil
                }.count
                if suffix == 0 { duplicateCount += collisions }
                if collisions == 0 {
                    for (member, target) in zip(group, candidates) {
                        targets[member.file] = target
                        reserved.insert(target.path.lowercased())
                    }
                    break
                }
                suffix += 1
            }
        }
        return (targets, duplicateCount)
    }
}
