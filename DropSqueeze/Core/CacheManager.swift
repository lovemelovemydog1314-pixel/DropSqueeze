import Foundation

enum CacheRetentionPolicy: String, CaseIterable, Identifiable, Sendable {
    case onQuit
    case oneDay
    case threeDays
    case sevenDays

    var id: String { rawValue }

    var title: String {
        switch self {
        case .onQuit: return "退出时清理"
        case .oneDay: return "保留 24 小时"
        case .threeDays: return "保留 3 天"
        case .sevenDays: return "保留 7 天"
        }
    }

    var ttlSeconds: TimeInterval? {
        switch self {
        case .onQuit: return nil
        case .oneDay: return 86_400
        case .threeDays: return 259_200
        case .sevenDays: return 604_800
        }
    }
}

enum CacheSizeLimit: Int, CaseIterable, Identifiable, Sendable {
    case mb200 = 200
    case mb500 = 500
    case mb1024 = 1024

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .mb200: return "200 MB"
        case .mb500: return "500 MB"
        case .mb1024: return "1 GB"
        }
    }

    var bytes: Int64 {
        Int64(rawValue) * 1_024 * 1_024
    }
}

struct CacheManager: Sendable {
    let cachesRoot: URL
    let temporaryRoot: URL

    init(cachesRoot: URL? = nil, temporaryRoot: URL? = nil) {
        self.cachesRoot = cachesRoot
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.temporaryRoot = temporaryRoot ?? FileManager.default.temporaryDirectory
    }

    var shelfStagingDirectory: URL {
        cachesRoot.appendingPathComponent("DropSqueezeShelf", isDirectory: true)
    }

    var undoBackupDirectory: URL {
        cachesRoot.appendingPathComponent("DropSqueezeUndo", isDirectory: true)
    }

    func ensureShelfStagingDirectory() -> URL? {
        do {
            try FileManager.default.createDirectory(at: shelfStagingDirectory, withIntermediateDirectories: true)
            return shelfStagingDirectory
        } catch {
            return nil
        }
    }

    func ensureUndoBackupDirectory() -> URL? {
        do {
            try FileManager.default.createDirectory(at: undoBackupDirectory, withIntermediateDirectories: true)
            return undoBackupDirectory
        } catch {
            return nil
        }
    }

    func isInsideShelfStaging(_ url: URL) -> Bool {
        let stagingPath = shelfStagingDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let candidatePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        return candidatePath == stagingPath || candidatePath.hasPrefix(stagingPath + "/")
    }

    func totalCacheBytes() -> Int64 {
        let shelfBytes = directoryByteCount(at: shelfStagingDirectory)
        let undoBytes = directoryByteCount(at: undoBackupDirectory)
        let tempBytes = appTemporaryEntries().reduce(into: Int64(0)) { total, url in
            total += entryByteCount(at: url)
        }
        return shelfBytes + undoBytes + tempBytes
    }

    @discardableResult
    func prune(
        policy: CacheRetentionPolicy,
        maxBytes: Int64,
        protectedURLs: Set<URL> = [],
        clearUndoBackups: Bool = false,
        clearAllShelfOnQuit: Bool = false,
        tempStaleAge: TimeInterval = 3_600,
        now: Date = Date()
    ) -> Int64 {
        let fileManager = FileManager.default
        var freedBytes: Int64 = 0

        if clearUndoBackups {
            let undoBytes = directoryByteCount(at: undoBackupDirectory)
            if fileManager.fileExists(atPath: undoBackupDirectory.path),
               (try? fileManager.removeItem(at: undoBackupDirectory)) != nil {
                freedBytes += undoBytes
            }
        }

        let tempCutoff = now.addingTimeInterval(-tempStaleAge)
        for tempURL in appTemporaryEntries() {
            let modDate = (try? tempURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if clearAllShelfOnQuit || modDate < tempCutoff {
                let bytes = entryByteCount(at: tempURL)
                if (try? fileManager.removeItem(at: tempURL)) != nil {
                    freedBytes += bytes
                }
            }
        }

        let protectedPaths = Set(protectedURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        var shelfEntries = enumerateRegularFiles(in: shelfStagingDirectory, skipTemporaryFiles: !clearAllShelfOnQuit)

        if clearAllShelfOnQuit {
            for entry in shelfEntries where !protectedPaths.contains(entry.standardizedPath) {
                if (try? fileManager.removeItem(at: entry.url)) != nil {
                    freedBytes += entry.size
                }
            }
        } else {
            if let ttl = policy.ttlSeconds {
                let cutoff = now.addingTimeInterval(-ttl)
                var remaining: [CachedFileEntry] = []
                remaining.reserveCapacity(shelfEntries.count)
                for entry in shelfEntries {
                    if !protectedPaths.contains(entry.standardizedPath), entry.modificationDate < cutoff {
                        if (try? fileManager.removeItem(at: entry.url)) != nil {
                            freedBytes += entry.size
                            continue
                        }
                    }
                    remaining.append(entry)
                }
                shelfEntries = remaining
            }

            let undoRemaining = directoryByteCount(at: undoBackupDirectory)
            let tempRemaining = appTemporaryEntries().reduce(into: Int64(0)) { $0 += entryByteCount(at: $1) }
            var currentTotal = shelfEntries.reduce(into: Int64(0)) { $0 += $1.size } + undoRemaining + tempRemaining

            if currentTotal > maxBytes {
                let evictable = shelfEntries
                    .filter { !protectedPaths.contains($0.standardizedPath) }
                    .sorted { $0.lruDate < $1.lruDate }
                for entry in evictable {
                    guard currentTotal > maxBytes else { break }
                    if (try? fileManager.removeItem(at: entry.url)) != nil {
                        currentTotal -= entry.size
                        freedBytes += entry.size
                    }
                }
            }
        }

        removeEmptySubdirectories(inside: shelfStagingDirectory)
        return freedBytes
    }

    @discardableResult
    func clearAllCaches(
        protectedURLs: Set<URL> = [],
        includeActiveTempEntries: Bool = false,
        tempStaleAge: TimeInterval = 3_600,
        now: Date = Date()
    ) -> Int64 {
        let fileManager = FileManager.default
        var freedBytes: Int64 = 0

        let undoBytes = directoryByteCount(at: undoBackupDirectory)
        if fileManager.fileExists(atPath: undoBackupDirectory.path),
           (try? fileManager.removeItem(at: undoBackupDirectory)) != nil {
            freedBytes += undoBytes
        }

        let protectedPaths = Set(protectedURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        for entry in enumerateRegularFiles(in: shelfStagingDirectory, skipTemporaryFiles: !includeActiveTempEntries) where !protectedPaths.contains(entry.standardizedPath) {
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                freedBytes += entry.size
            }
        }
        removeEmptySubdirectories(inside: shelfStagingDirectory)

        let tempCutoff = now.addingTimeInterval(-tempStaleAge)
        for tempURL in appTemporaryEntries() {
            let modDate = (try? tempURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if includeActiveTempEntries || modDate < tempCutoff {
                let bytes = entryByteCount(at: tempURL)
                if (try? fileManager.removeItem(at: tempURL)) != nil {
                    freedBytes += bytes
                }
            }
        }

        return freedBytes
    }

    static func removeEmptyCompressedDirectories(containing fileURL: URL, stopAt boundaryURL: URL? = nil) {
        let fileManager = FileManager.default
        guard let boundaryURL,
              (try? boundaryURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            return
        }
        let resolvedBoundary = boundaryURL.resolvingSymlinksInPath().standardizedFileURL
        let boundaryPath = resolvedBoundary.path
        let startDir = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard startDir.path.hasPrefix(boundaryPath + "/") else { return }

        var compressedDir: URL?
        var cursor = startDir
        while cursor.path != "/" {
            if cursor.path == boundaryPath {
                break
            }
            if cursor.lastPathComponent == "Compressed",
               cursor.deletingLastPathComponent().path == boundaryPath {
                compressedDir = cursor
                break
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }

        guard let targetCompressedDir = compressedDir else { return }
        let compressedPath = targetCompressedDir.path

        var walk = startDir
        while walk.path != "/" {
            guard fileManager.fileExists(atPath: walk.path) else { break }
            guard let children = try? fileManager.contentsOfDirectory(at: walk, includingPropertiesForKeys: nil, options: []) else {
                break
            }
            let meaningfulChildren = children.filter { $0.lastPathComponent != ".DS_Store" }
            guard meaningfulChildren.isEmpty else { break }

            for item in children where item.lastPathComponent == ".DS_Store" {
                try? fileManager.removeItem(at: item)
            }
            do {
                try fileManager.removeItem(at: walk)
            } catch {
                break
            }
            if walk.path == compressedPath { break }
            let parent = walk.deletingLastPathComponent()
            if parent.path == walk.path { break }
            walk = parent
        }
    }

    // MARK: - Helpers

    private struct CachedFileEntry {
        let url: URL
        let standardizedPath: String
        let size: Int64
        let modificationDate: Date
        let lruDate: Date
    }

    private func enumerateRegularFiles(in directory: URL, skipTemporaryFiles: Bool = true) -> [CachedFileEntry] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey, .creationDateKey],
                options: [.skipsPackageDescendants]
              ) else {
            return []
        }

        var entries: [CachedFileEntry] = []
        for case let fileURL as URL in enumerator {
            if skipTemporaryFiles && fileURL.lastPathComponent.hasPrefix(".dropsqueeze-") {
                continue
            }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .contentAccessDateKey, .creationDateKey]),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let modDate = values.contentModificationDate ?? values.creationDate ?? .distantPast
            let lruDate = values.contentAccessDate ?? modDate
            entries.append(CachedFileEntry(
                url: fileURL,
                standardizedPath: fileURL.resolvingSymlinksInPath().standardizedFileURL.path,
                size: size,
                modificationDate: modDate,
                lruDate: lruDate
            ))
        }
        return entries
    }

    private func appTemporaryEntries() -> [URL] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: temporaryRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return []
        }
        return children.filter { url in
            let name = url.lastPathComponent
            return name.hasPrefix("dropsqueeze-") || name.hasPrefix(".dropsqueeze-")
        }
    }

    private func entryByteCount(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        if values?.isDirectory == true {
            return directoryByteCount(at: url)
        }
        if values?.isRegularFile == true {
            return Int64(values?.fileSize ?? 0)
        }
        return 0
    }

    private func directoryByteCount(at directory: URL) -> Int64 {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsPackageDescendants]
              ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    private func removeEmptySubdirectories(inside root: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path),
              let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsPackageDescendants]
              ) else {
            return
        }
        var directories: [URL] = []
        for case let itemURL as URL in enumerator {
            if (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                directories.append(itemURL)
            }
        }
        for dir in directories.sorted(by: { $0.path.count > $1.path.count }) {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: dir.path), contents.isEmpty else { continue }
            try? fileManager.removeItem(at: dir)
        }
    }
}
