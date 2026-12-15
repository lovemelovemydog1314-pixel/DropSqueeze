import AppKit
import AVFoundation
import Combine
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct MediaTechnicalDetails: Codable, Equatable {
    let format: String
    let width: Int?
    let height: Int?
    let framesPerSecond: Double?
    let videoCodec: String?
    let audioTrackCount: Int?
    let pageCount: Int?

    var summary: String {
        var values = [BackgroundLocalization.tr(format)]
        if let width, let height { values.append("\(width) × \(height)") }
        if let videoCodec { values.append(BackgroundLocalization.tr(videoCodec)) }
        if let framesPerSecond, let roundedFrameRate = Int(exactly: framesPerSecond.rounded()) {
            values.append("\(roundedFrameRate) fps")
        }
        if let audioTrackCount { values.append(BackgroundLocalization.tr(audioTrackCount == 0 ? "无音轨" : "含音轨")) }
        if let pageCount { values.append(pageCount == 1 ? BackgroundLocalization.tr("1 页") : BackgroundLocalization.tr("%d 页", pageCount)) }
        return values.joined(separator: " · ")
    }

    static func read(from url: URL, kind: HistoryItem.Kind) async -> MediaTechnicalDetails? {
        switch kind {
        case .imageFile:
            return imageDetails(at: url)
        case .videoFile:
            return await videoDetails(at: url)
        case .pdfFile:
            return pdfDetails(at: url)
        case .clipboardImage:
            return nil
        }
    }

    private static func imageDetails(at url: URL) -> MediaTechnicalDetails? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let typeIdentifier = CGImageSourceGetType(source) as String?
        let format = typeIdentifier.flatMap { UTType($0)?.preferredFilenameExtension?.uppercased() }
            ?? url.pathExtension.uppercased()
        return MediaTechnicalDetails(
            format: format.isEmpty ? "图片" : format,
            width: properties[kCGImagePropertyPixelWidth] as? Int,
            height: properties[kCGImagePropertyPixelHeight] as? Int,
            framesPerSecond: nil,
            videoCodec: nil,
            audioTrackCount: nil,
            pageCount: nil
        )
    }

    private static func videoDetails(at url: URL) async -> MediaTechnicalDetails? {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let naturalSize = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let orientedBounds = CGRect(origin: .zero, size: naturalSize).applying(transform)
            let width = Int(exactly: abs(orientedBounds.width).rounded())
            let height = Int(exactly: abs(orientedBounds.height).rounded())
            let frameRate = Double(try await track.load(.nominalFrameRate))
            let descriptions = try await track.load(.formatDescriptions)
            let codec = descriptions.first.map { videoCodecName(CMFormatDescriptionGetMediaSubType($0)) }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            return MediaTechnicalDetails(
                format: url.pathExtension.uppercased().isEmpty ? "视频" : url.pathExtension.uppercased(),
                width: width == 0 ? nil : width,
                height: height == 0 ? nil : height,
                framesPerSecond: frameRate.isFinite && frameRate > 0 ? frameRate : nil,
                videoCodec: codec,
                audioTrackCount: audioTracks.count,
                pageCount: nil
            )
        } catch {
            return nil
        }
    }

    private static func pdfDetails(at url: URL) -> MediaTechnicalDetails? {
        guard let document = PDFDocument(url: url) else { return nil }
        return MediaTechnicalDetails(
            format: "PDF",
            width: nil,
            height: nil,
            framesPerSecond: nil,
            videoCodec: nil,
            audioTrackCount: nil,
            pageCount: document.pageCount
        )
    }

    private static func videoCodecName(_ subtype: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((subtype >> 24) & 0xff),
            UInt8((subtype >> 16) & 0xff),
            UInt8((subtype >> 8) & 0xff),
            UInt8(subtype & 0xff)
        ]
        let code = String(bytes: bytes, encoding: .ascii)?.lowercased() ?? ""
        switch code {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "apch", "apcn", "apcs", "apco": return "ProRes"
        default: return code.uppercased().isEmpty ? "视频编码" : code.uppercased()
        }
    }
}

struct HistoryItem: Codable, Identifiable {
    enum Kind: String, Codable {
        case clipboardImage
        case imageFile
        case videoFile
        case pdfFile
    }

    let id: UUID
    let name: String
    let kind: Kind
    let originalBytes: Int64
    let resultBytes: Int64
    let date: Date
    let sourcePath: String?
    let outputPath: String?
    let sourceBookmarkData: Data?
    let outputBookmarkData: Data?
    let sourceDetails: MediaTechnicalDetails?
    let outputDetails: MediaTechnicalDetails?

    var savedBytes: Int64 { max(0, originalBytes - resultBytes) }

    init(
        id: UUID = UUID(),
        name: String,
        kind: Kind,
        originalBytes: Int64,
        resultBytes: Int64,
        outputPath: String? = nil,
        sourceURL: URL? = nil,
        outputURL: URL? = nil,
        sourceDetails: MediaTechnicalDetails? = nil,
        outputDetails: MediaTechnicalDetails? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.originalBytes = originalBytes
        self.resultBytes = resultBytes
        self.date = Date()
        self.sourcePath = sourceURL?.path
        self.outputPath = outputURL?.path ?? outputPath
        self.sourceBookmarkData = Self.makeBookmark(for: sourceURL)
        self.outputBookmarkData = Self.makeBookmark(for: outputURL)
        self.sourceDetails = sourceDetails
        self.outputDetails = outputDetails
    }

    private init(
        id: UUID,
        name: String,
        kind: Kind,
        originalBytes: Int64,
        resultBytes: Int64,
        date: Date,
        sourcePath: String?,
        outputPath: String?,
        sourceBookmarkData: Data?,
        outputBookmarkData: Data?,
        sourceDetails: MediaTechnicalDetails?,
        outputDetails: MediaTechnicalDetails?
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.originalBytes = originalBytes
        self.resultBytes = resultBytes
        self.date = date
        self.sourcePath = sourcePath
        self.outputPath = outputPath
        self.sourceBookmarkData = sourceBookmarkData
        self.outputBookmarkData = outputBookmarkData
        self.sourceDetails = sourceDetails
        self.outputDetails = outputDetails
    }

    func updatingOutput(
        outputURL: URL,
        resultBytes: Int64,
        outputDetails: MediaTechnicalDetails? = nil
    ) -> HistoryItem {
        HistoryItem(
            id: id,
            name: name,
            kind: kind,
            originalBytes: originalBytes,
            resultBytes: resultBytes,
            date: date,
            sourcePath: sourcePath,
            outputPath: outputURL.path,
            sourceBookmarkData: sourceBookmarkData,
            outputBookmarkData: Self.makeBookmark(for: outputURL),
            sourceDetails: sourceDetails,
            outputDetails: outputDetails ?? self.outputDetails
        )
    }

    var resolvedSourceURL: URL? {
        Self.resolveURL(bookmarkData: sourceBookmarkData, fallbackPath: sourcePath)
    }

    var resolvedOutputURL: URL? {
        Self.resolveURL(bookmarkData: outputBookmarkData, fallbackPath: outputPath)
    }

    static func isTrashedURL(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        if components.contains(".Trash") || components.contains(".Trashes") {
            return true
        }
        var relationship: FileManager.URLRelationship = .other
        if (try? FileManager.default.getRelationship(
            &relationship,
            of: .trashDirectory,
            in: .userDomainMask,
            toItemAt: url
        )) != nil, relationship == .contains {
            return true
        }
        return false
    }

    private static func resolveURL(bookmarkData: Data?, fallbackPath: String?) -> URL? {
        if let bookmarkData, let resolved = resolveBookmark(bookmarkData) {
            return isTrashedURL(resolved) ? nil : resolved
        }
        guard let fallbackPath else { return nil }
        let url = URL(fileURLWithPath: fallbackPath)
        return isTrashedURL(url) ? nil : url
    }

    private static func makeBookmark(for url: URL?) -> Data? {
        guard let url else { return nil }
        return try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func resolveBookmark(_ data: Data?) -> URL? {
        guard let data else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }
}

private struct FileCompressionOutcome {
    let outputURL: URL
    let originalBytes: Int64
    let resultBytes: Int64
    let didConvertFormat: Bool
}

/// Why a file did or did not produce a compressed copy. The folder watcher relies on the
/// difference between a permanent and a temporary failure to decide whether to try again.
private enum FileProcessingResult {
    case compressed(FileCompressionOutcome)
    /// The file is already as small as this configuration can make it.
    case unchanged
    /// Unsupported, not permitted, or the user is not entitled to this feature.
    case rejected
    case cancelled
    /// Reading, writing or the daily quota failed in a way that may resolve on its own.
    case retryable

    var outcome: FileCompressionOutcome? {
        if case .compressed(let outcome) = self { return outcome }
        return nil
    }
}

enum DropModifierMode {
    case standard
    case aggressive
    case highFidelity
}

private struct DropShelfUndoRecord {
    let sourceURL: URL
    let backupURL: URL
    let replacedOutputURL: URL
    let originalExtensionChanged: Bool
}

private struct DropShelfSourceAccess {
    let sourceURL: URL
    let securityScopeURL: URL
    var parentScopeURL: URL? = nil
}

private struct ManualQueueItem {
    let id: UUID
    let batchID: UUID
    let url: URL
    let securityScopeURL: URL
    var profileOverride: SavedCompressionProfile? = nil
    var customOutputDirectory: URL? = nil
    var replaceItemID: UUID? = nil
    var preserveShelfOrderIndex: Int? = nil
    var suppressShelfAutoReplace: Bool = false
}

struct DroppedMediaFile {
    let url: URL
    let securityScopeURL: URL
    let relativeSubdirectory: String?

    init(url: URL, securityScopeURL: URL, relativeSubdirectory: String? = nil) {
        self.url = url
        self.securityScopeURL = securityScopeURL
        self.relativeSubdirectory = relativeSubdirectory
    }
}

enum BatchMediaFileScanner {
    static let defaultMaximumFiles = 2_000

    static func normalizedFileURL(_ url: URL) -> URL {
        let nsURL = url as NSURL
        if nsURL.isFileReferenceURL(), let pathURL = nsURL.filePathURL {
            return pathURL
        }
        return url.standardizedFileURL
    }

    static func expand(_ urls: [URL], maximumFiles: Int = defaultMaximumFiles) -> [DroppedMediaFile] {
        guard maximumFiles > 0 else { return [] }
        var results: [DroppedMediaFile] = []
        var seenPaths = Set<String>()

        for rawURL in urls where rawURL.isFileURL {
            let startedAccess = rawURL.startAccessingSecurityScopedResource()
            defer { if startedAccess { rawURL.stopAccessingSecurityScopedResource() } }
            let url = normalizedFileURL(rawURL)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink == false else { continue }
            if values.isDirectory == true {
                if let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        if results.count >= maximumFiles { break }
                        guard isSupported(fileURL, within: url),
                              seenPaths.insert(fileURL.standardizedFileURL.path).inserted else { continue }
                        let rootComponents = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
                        let fileDirComponents = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.pathComponents
                        let relativeComponents = fileDirComponents.dropFirst(rootComponents.count)
                        if relativeComponents.first == "Compressed" { continue }
                        let relativeSubdir = relativeComponents.joined(separator: "/")
                        results.append(DroppedMediaFile(url: fileURL, securityScopeURL: rawURL, relativeSubdirectory: relativeSubdir))
                    }
                }
            } else if isSupported(url), seenPaths.insert(url.standardizedFileURL.path).inserted {
                results.append(DroppedMediaFile(url: url, securityScopeURL: rawURL))
            }
            if results.count >= maximumFiles { break }
        }
        return results
    }

    static func isRegularInput(_ url: URL, within directory: URL? = nil) -> Bool {
        let resolvedURL = normalizedFileURL(url)
        guard resolvedURL.isFileURL,
              let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return false }
        guard let directory else { return true }
        let resolvedDirectory = normalizedFileURL(directory)
        let root = resolvedDirectory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let file = resolvedURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return file.count > root.count && file.starts(with: root)
    }

    static func isSupported(_ url: URL, within directory: URL? = nil) -> Bool {
        guard isRegularInput(url, within: directory) else { return false }
        let extensionName = url.pathExtension.lowercased()
        return extensionName == "svg"
            || ImageCompressor.typeIdentifier(forFileExtension: extensionName) != nil
            || ["mov", "mp4", "m4v", "pdf"].contains(extensionName)
            || ImageCompressor.detectedTypeIdentifier(at: url) != nil
    }
}

struct QueueProfileChoice: Equatable {
    let identifier: String
    let profile: SavedCompressionProfile?

    var title: String { profile?.name ?? "当前设置" }

    static func resolve(_ identifier: String, savedProfiles: [SavedCompressionProfile]) -> QueueProfileChoice? {
        if CompressionProfileReference.isCurrent(identifier) {
            return QueueProfileChoice(identifier: identifier, profile: nil)
        }
        guard let profile = CompressionProfileReference.resolve(identifier, savedProfiles: savedProfiles) else {
            return nil
        }
        return QueueProfileChoice(identifier: identifier, profile: profile)
    }
}

enum CompressionQueueState: String, Identifiable {
    case queued
    case processing
    case completed
    case skipped
    case cancelled

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queued: return "排队中"
        case .processing: return "处理中"
        case .completed: return "完成"
        case .skipped: return "跳过"
        case .cancelled: return "已取消"
        }
    }
}

struct CompressionQueueJob: Identifiable {
    let id: UUID
    let url: URL
    let securityScopeURL: URL
    var state: CompressionQueueState
    var progress: Double?
    var detail: String?
    var localizedDetail: (@MainActor () -> String)?
    var startedAt: Date?
    var finishedAt: Date?
    var profileIdentifier = CompressionProfileReference.currentIdentifier
    var profileOverride: SavedCompressionProfile?
    var customOutputDirectory: URL? = nil
}

private struct ManualQueueBatch {
    var remainingCount: Int
    var outcomes: [FileCompressionOutcome] = []
}

enum ShortcutCompressionError: LocalizedError {
    case batchRequiresPro
    case pdfRequiresPro
    case selectedProfileUnavailable
    case selectedFeatureRequiresPro
    case invalidMaximumSize
    case noSupportedFiles

    var errorDescription: String? {
        switch self {
        case .batchRequiresPro: return BackgroundLocalization.tr("快捷指令批量压缩需要 DropSqueeze Pro。")
        case .pdfRequiresPro: return BackgroundLocalization.tr("PDF 压缩需要 DropSqueeze Pro。")
        case .selectedProfileUnavailable: return BackgroundLocalization.tr("所选压缩配置已删除，请在快捷指令中重新选择。")
        case .selectedFeatureRequiresPro: return BackgroundLocalization.tr("此压缩配置包含 Pro 功能，请升级后继续。")
        case .invalidMaximumSize: return BackgroundLocalization.tr("图片体积上限需为 0.1–5000 MB，视频上限需为 1–5000 MB。")
        case .noSupportedFiles: return BackgroundLocalization.tr("没有生成压缩副本；请检查文件格式或选择更大的输出预设。")
        }
    }
}

private actor FileProcessingGate {
    private var isRunning = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isRunning {
            isRunning = true
            return
        }
        await withCheckedContinuation { continuation in waiters.append(continuation) }
    }

    func release() {
        if waiters.isEmpty {
            isRunning = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static weak var shared: AppModel?

    private enum StatusArgument {
        case text(String)
        case localized(String)
        case integer(Int)
        case error(Error)

        @MainActor var value: CVarArg {
            switch self {
            case .text(let value): return value
            case .localized(let key): return L10n.tr(key)
            case .integer(let value): return value
            case .error(let error): return error.localizedDescription
            }
        }
    }

    private struct StatusText {
        var key: String
        var arguments: [StatusArgument] = []
    }

    @Published private var statusText = StatusText(key: "拖入图片或视频即可压缩")
    private(set) var statusMessage: String {
        get { Self.localizedStatus(statusText) }
        set { statusText = StatusText(key: newValue) }
    }

    private static func localizedStatus(_ status: StatusText) -> String {
        LocalizationManager.shared.tr(status.key, lang: LocalizationManager.shared.currentLanguage,
                                      args: status.arguments.map(\.value))
    }

    private func setStatus(_ key: String, _ arguments: StatusArgument...) {
        statusText = StatusText(key: key, arguments: arguments)
    }
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var monitoredFolders: [MonitoredFolder] = []
    @Published private(set) var outputFolderURL: URL?
    @Published private(set) var requiresOutputFolderAuthorization = false
    @Published private(set) var currentFileName: String?
    @Published private(set) var currentProgress: Double?
    @Published private(set) var queuedFileCount = 0
    @Published private(set) var isManualQueueRunning = false
    @Published private(set) var isManualQueuePaused = false
    @Published private(set) var queueJobs: [CompressionQueueJob] = []
    @Published private(set) var estimatedQueueRemainingSeconds: TimeInterval?
    @Published private(set) var isProcessing = false
    @Published private(set) var canUndoClipboardCompression = false
    @Published private(set) var clipboardCollectionItems: [ClipboardCollectionItem] = []
    @Published private(set) var dropShelfItems: [HistoryItem] = []
    @Published private(set) var replacedShelfItemIDs: Set<UUID> = []
    @Published private(set) var isRecompressingShelf = false
    @Published private(set) var dropZoneNotice: String?
    @Published private(set) var isDropZoneVisible = UserDefaults.standard.bool(forKey: "DropSqueeze.DropZoneVisible")
    @Published private(set) var dropRequestCount = 0
    @Published private(set) var paywallRequest: PaywallRequest?
    @Published var latestRecognizedText: String?
    @Published var toggleDropZoneHotkeyConflict = false
    @Published var compressClipboardHotkeyConflict = false
    @Published private(set) var cacheSizeBytes: Int64 = 0

    let settings = RulesSettings()
    let purchaseManager = PurchaseManager()
    let cacheManager = CacheManager()

    var showDropZoneHandler: (() -> Void)?
    var hideDropZoneHandler: (() -> Void)?
    var dropZoneIsPresentedProvider: (() -> Bool)?
    var dropAcceptedHandler: (() -> Void)?
    var showPaywallHandler: (() -> Void)?
    var showVideoQuickEditHandler: (() -> Void)?
    var showComparisonHandler: ((HistoryItem) -> Void)?
    var showSavingsCardHandler: (() -> Void)?
    var showPrivacyPolicyHandler: (() -> Void)?
    var showFloatingPillHandler: (() -> Void)?
    var globalHotkeysChangedHandler: ((Bool) -> Void)?
    var hotkeysConfigChangedHandler: (() -> Void)?
    var hotkeysSuspendedChangedHandler: ((Bool) -> Void)?
    var compressionNotificationHandler: ((CompressionNotice) -> Void)?

    private enum FileSource: Equatable {
        case automatic
        case manualDrop
        case shortcut
    }

    private enum UndoAction {
        case image(data: Data, typeIdentifier: String, changeCount: Int)
        case files(urls: [URL], changeCount: Int)

        var changeCount: Int {
            switch self {
            case .image(_, _, let value), .files(_, let value): return value
            }
        }
    }

    private let defaults = UserDefaults.standard
    private let clipboardMonitor = ClipboardMonitor()
    private var clipboardCollection = ClipboardCollectionBuffer()
    private let fileProcessingGate = FileProcessingGate()
    private let usageTracker = UsageTracker()
    private let reviewPromptTracker = ReviewPromptTracker()
    private var folderBookmarks: [FolderBookmark] = []
    private var directoryWatchers: [UUID: DirectoryWatcher] = [:]
    private var scopedFolderURLs: [UUID: URL] = [:]
    private var pendingClipboardPayload: ClipboardPayload?
    private var clipboardGeneration = UUID()
    private var manualQueueGeneration = UUID()
    private var dropZoneNoticeWorkItem: DispatchWorkItem?
    private var recognitionTask: Task<Void, Never>?
    private var manualFileQueue: [ManualQueueItem] = []
    private var manualQueueBatches: [UUID: ManualQueueBatch] = [:]
    private var dropShelfSourceAccess: [UUID: DropShelfSourceAccess] = [:]
    private var dropShelfUndoRecords: [UUID: DropShelfUndoRecord] = [:]
    private var shelfRecompressTask: Task<Void, Never>?
    private var shelfRecompressGeneration = UUID()
    private var completedQueueDurations: [TimeInterval] = []
    private var processingFilePaths: Set<String> = []
    private var generatedOutputPaths: [String: Date] = [:]
    private var activeVideoCancellation: VideoTranscoderCancellation?
    private var activeFileSource: FileSource?
    private var activeProgressID: UUID?
    private var clipboardTaskRunning = false
    private var undoAction: UndoAction?
    private var undoActionID: UUID?
    private var processingCount = 0
    private var didStart = false
    private var isAutomationActive = false

    private let folderBookmarksKey = "monitoredFolderBookmarks"
    private let legacyBookmarkKey = "watchedFolderBookmark"
    private let outputFolderBookmarkKey = "outputFolderBookmark"
    private let historyKey = "compressionHistory"
    private let totalSavedKey = "totalSavedBytes"
    private let totalCountKey = "totalCompressionCount"
    private let dailyCountKey = "dailyCompressionCount"
    private let dailyCountDateKey = "dailyCompressionDate"
    private let generatedOutputPathsKey = "generatedOutputPaths"

    /// How long the app remembers that a file is its own output, so a restart cannot re-compress it.
    private static let generatedOutputRetention: TimeInterval = 30 * 86_400
    private static let generatedOutputLimit = 2_000

    var totalSavedBytes: Int64 { defaults.object(forKey: totalSavedKey) as? Int64 ?? 0 }
    var weeklySavedBytes: Int64 { usageTracker.weeklySavedBytes }
    var automaticImageCountToday: Int { usageTracker.imageCountToday }
    var automaticVideoCountToday: Int { usageTracker.videoCountToday }
    var isWatchingFolder: Bool { !directoryWatchers.isEmpty }
    func isFolderWatching(_ folder: MonitoredFolder) -> Bool { directoryWatchers[folder.id] != nil }
    var watchedFolderPath: String? {
        monitoredFolders.first(where: { directoryWatchers[$0.id] != nil })?.path
    }

    var totalCompressionCount: Int {
        defaults.integer(forKey: totalCountKey)
    }

    var todayCompressionCount: Int {
        guard let date = defaults.object(forKey: dailyCountDateKey) as? Date,
              Calendar.current.isDateInToday(date) else { return 0 }
        return defaults.integer(forKey: dailyCountKey)
    }

    var latestOutputURL: URL? {
        history.lazy.compactMap { item -> URL? in
            guard let url = item.resolvedOutputURL else { return nil }
            let startedAccess = url.startAccessingSecurityScopedResource()
            defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }.first
    }

    init() {
        Self.shared = self
        if let data = defaults.data(forKey: historyKey),
           let items = try? PropertyListDecoder().decode([HistoryItem].self, from: data) {
            history = items
        }

        if let data = defaults.data(forKey: generatedOutputPathsKey),
           let stored = try? PropertyListDecoder().decode([String: Date].self, from: data) {
            generatedOutputPaths = stored.filter { Date().timeIntervalSince($0.value) < Self.generatedOutputRetention }
        }

        if let data = defaults.data(forKey: outputFolderBookmarkKey) {
            if let (url, refreshedData) = Self.resolveBookmark(data) {
                outputFolderURL = url
                if refreshedData != data { defaults.set(refreshedData, forKey: outputFolderBookmarkKey) }
            } else {
                requiresOutputFolderAuthorization = true
            }
        }

        if let data = defaults.data(forKey: folderBookmarksKey),
           let records = try? PropertyListDecoder().decode([FolderBookmark].self, from: data) {
            folderBookmarks = records
        } else if let legacyData = defaults.data(forKey: legacyBookmarkKey),
                  let (url, refreshedData) = Self.resolveBookmark(legacyData) {
            folderBookmarks = [FolderBookmark(path: url.path, bookmarkData: refreshedData)]
            defaults.removeObject(forKey: legacyBookmarkKey)
            persistFolderBookmarks()
        }
        monitoredFolders = folderBookmarks.map { MonitoredFolder(id: $0.id, path: $0.path, rule: $0.rule) }

        purchaseManager.onEntitlementChanged = { [weak self] isPro in
            self?.handleEntitlementChange(isPro: isPro)
        }
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        _ = cacheManager.prune(
            policy: settings.cacheRetentionPolicy,
            maxBytes: settings.cacheMaxSizeMB.bytes,
            protectedURLs: activeShelfProtectedURLs,
            clearUndoBackups: true
        )
        refreshCacheSize()
        purchaseManager.start()
        Task { [weak self] in
            guard let self else { return }
            await self.purchaseManager.refreshEntitlements()
            guard self.didStart else { return }
            if !self.purchaseManager.isPro { self.settings.disableProFeatures() }
            self.activateAutomation()
        }
    }

    func stop() {
        didStart = false
        isAutomationActive = false
        stopManualQueue()
        activeVideoCancellation?.cancel()
        shelfRecompressGeneration = UUID()
        shelfRecompressTask?.cancel()
        shelfRecompressTask = nil
        clearAllDropShelfUndoBackups()
        dropShelfSourceAccess.removeAll()
        reviewPromptTracker.cancelPendingPrompt()
        invalidateClipboardWork()
        clearRecognizedText()
        clipboardMonitor.stop()
        stopAllFolderWatchers()
        _ = cacheManager.prune(
            policy: settings.cacheRetentionPolicy,
            maxBytes: settings.cacheMaxSizeMB.bytes,
            protectedURLs: [],
            clearUndoBackups: true,
            clearAllShelfOnQuit: settings.cacheRetentionPolicy == .onQuit
        )
    }

    func setClipboardMonitoringEnabled(_ enabled: Bool) {
        settings.setClipboardMonitoringEnabled(enabled)
        if !enabled { invalidateClipboardWork() }
        updateClipboardMonitorState()
        statusMessage = enabled ? "已开启剪贴板自动压缩" : "已暂停剪贴板自动压缩"
    }

    func setClipboardCollectionEnabled(_ enabled: Bool) {
        settings.setClipboardCollectionEnabled(enabled)
        updateClipboardMonitorState()
        if enabled, let currentPayload = ClipboardMonitor.currentPayload() {
            collectClipboardPayload(currentPayload)
        }
        statusMessage = enabled ? "剪贴板收集栏已开启；内容仅保留到退出应用" : "剪贴板收集已关闭"
    }

    func copyClipboardCollectionItem(_ item: ClipboardCollectionItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects(item.pasteboardItems()) else {
            statusMessage = "无法将内容放回剪贴板"
            return
        }
        setStatus("已放回剪贴板：%@", .text(item.displayName))
    }

    func removeClipboardCollectionItem(_ item: ClipboardCollectionItem) {
        clipboardCollection.remove(id: item.id)
        clipboardCollectionItems = clipboardCollection.items
    }

    func clearClipboardCollection() {
        clipboardCollection.clear()
        clipboardCollectionItems = []
        statusMessage = "剪贴板收集栏已清空"
    }

    func setFolderMonitoringEnabled(_ enabled: Bool) {
        settings.setFolderMonitoringEnabled(enabled)
        guard didStart else { return }
        if enabled {
            restoreFolderWatchers()
        } else {
            stopAllFolderWatchers()
            statusMessage = "已暂停文件夹自动监控"
        }
    }

    func setVideoOutputPreset(_ preset: VideoOutputPreset) {
        settings.setVideoOutputPreset(preset)
        setStatus("视频输出预设已设为：%@", .localized(preset.title))
    }

    func applyCompressionScenario(_ scenario: CompressionScenario) {
        if let feature = scenario.requiredProFeature, !purchaseManager.isPro {
            requestPro(for: .feature(feature))
            return
        }
        if let typeIdentifier = scenario.profile.imageFileOutputFormat.typeIdentifier,
           !ImageCompressor.encodingAvailable(for: typeIdentifier) {
            statusMessage = "当前 macOS 无法应用此预设的图片格式"
            return
        }
        settings.applyScenario(scenario)
        setStatus("已应用预设：%@", .localized(scenario.title))
    }

    @discardableResult
    func applySavedProfile(_ profile: SavedCompressionProfile) -> Bool {
        if let feature = profile.requiredProFeature, !purchaseManager.isPro {
            requestPro(for: .feature(feature))
            return false
        }
        if let type = profile.imageFileOutputFormat.typeIdentifier, !ImageCompressor.encodingAvailable(for: type) {
            statusMessage = "当前 macOS 无法编码为此预设的图片格式"
            return false
        }
        settings.apply(profile)
        setStatus("已应用配置：%@", .text(profile.name))
        return true
    }

    func setImageFileOutputFormat(_ format: ImageFileOutputFormat) {
        if let typeIdentifier = format.typeIdentifier,
           !ImageCompressor.encodingAvailable(for: typeIdentifier) {
            statusMessage = "当前 macOS 无法编码为所选图片格式"
            return
        }
        if format == .webP {
            guard purchaseManager.isPro else {
                requestPro(for: .feature(.fileWebPOutput))
                return
            }
        }
        settings.setImageFileOutputFormat(format)
        setStatus("文件图片输出格式已设为：%@", .localized(format.title))
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        settings.setNotificationsEnabled(enabled)
        statusMessage = enabled ? "压缩完成通知已开启" : "压缩完成通知已关闭"
    }

    func setProFeature(_ feature: ProFeature, enabled: Bool) {
        guard enabled else {
            settings.set(feature, enabled: false)
            return
        }
        guard purchaseManager.isPro else {
            requestPro(for: .feature(feature))
            return
        }
        if (feature == .clipboardWebPOutput || feature == .fileWebPOutput),
           !ImageCompressor.webPEncodingAvailable {
            statusMessage = "此 macOS 版本暂不支持 WebP 编码"
            return
        }
        settings.set(feature, enabled: true)
    }

    func chooseWatchedFolder() {
        guard purchaseManager.isPro || folderBookmarks.isEmpty else {
            requestPro(for: .secondFolder)
            return
        }

        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择截图和录屏监控文件夹")
        panel.message = L10n.tr("只会处理名称像截图或录屏的图片，以及录屏 MOV。")
        panel.prompt = L10n.tr("添加文件夹")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !folderBookmarks.contains(where: { $0.path == url.path }) else {
            statusMessage = "此文件夹已添加"
            return
        }

        do {
            let data = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            guard let (scopedURL, bookmarkData) = Self.resolveBookmark(data) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let folder = FolderBookmark(path: scopedURL.path, bookmarkData: bookmarkData)
            folderBookmarks.append(folder)
            persistFolderBookmarks()
            if settings.folderMonitoringEnabled && didStart {
                installFolderWatcher(for: folder, url: scopedURL)
            } else {
                statusMessage = "已添加文件夹；开启文件夹监控后生效"
            }
        } catch {
            setStatus("无法保存文件夹授权：%@", .error(error))
        }
    }

    func chooseOutputFolder() {
        let currentFolder = outputFolderURL
        let startedCurrentFolderAccess = currentFolder?.startAccessingSecurityScopedResource() ?? false
        defer { if startedCurrentFolderAccess { currentFolder?.stopAccessingSecurityScopedResource() } }

        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择压缩结果保存位置")
        panel.message = L10n.tr("所有文件压缩结果会保存到此文件夹；原文件保持不变。")
        panel.prompt = L10n.tr("使用此文件夹")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = currentFolder
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            guard let (scopedURL, bookmarkData) = Self.resolveBookmark(data) else {
                throw CocoaError(.fileReadNoPermission)
            }
            outputFolderURL = scopedURL
            requiresOutputFolderAuthorization = false
            defaults.set(bookmarkData, forKey: outputFolderBookmarkKey)
            setStatus("压缩结果将保存到：%@", .text(url.lastPathComponent))
        } catch {
            setStatus("无法保存输出文件夹授权：%@", .error(error))
        }
    }

    func resetOutputFolder() {
        outputFolderURL = nil
        requiresOutputFolderAuthorization = false
        defaults.removeObject(forKey: outputFolderBookmarkKey)
        statusMessage = "压缩结果将保存到各原文件所在文件夹"
    }

    func removeWatchedFolder(_ folder: MonitoredFolder) {
        stopFolderWatcher(id: folder.id)
        folderBookmarks.removeAll { $0.id == folder.id }
        persistFolderBookmarks()
        setStatus("已移除文件夹：%@", .text(folder.displayName))
    }

    func updateFolderRule(_ id: UUID, rule: FolderWatchRule) {
        guard let index = folderBookmarks.firstIndex(where: { $0.id == id }), folderBookmarks[index].rule != rule else { return }
        folderBookmarks[index].rule = rule
        persistFolderBookmarks()
        if let url = scopedFolderURLs[id] {
            stopFolderWatcher(id: id)
            installFolderWatcher(for: folderBookmarks[index], url: url)
        }
        statusMessage = "监控规则已更新"
    }

    func stopWatchingFolder() {
        setFolderMonitoringEnabled(false)
    }

    func setGlobalHotkeysEnabled(_ enabled: Bool) {
        settings.setGlobalHotkeysEnabled(enabled)
        globalHotkeysChangedHandler?(enabled)
    }

    func setToggleDropZoneShortcut(_ shortcut: HotKeyShortcut?) {
        settings.setToggleDropZoneShortcut(shortcut)
        hotkeysConfigChangedHandler?()
    }

    func setCompressClipboardShortcut(_ shortcut: HotKeyShortcut?) {
        settings.setCompressClipboardShortcut(shortcut)
        hotkeysConfigChangedHandler?()
    }

    func setHotkeysSuspended(_ suspended: Bool) {
        hotkeysSuspendedChangedHandler?(suspended)
    }

    func setPreserveFolderStructure(_ enabled: Bool) {
        settings.setPreserveFolderStructure(enabled)
    }

    func processDroppedURLs(
        _ urls: [URL],
        modifierMode: DropModifierMode = .standard
    ) {
        clearDropZoneNotice()
        NSLog("[DropZone] processDroppedURLs inputCount=%d urls=%@",
              urls.count,
              urls.map(\.absoluteString).joined(separator: ", "))
        let validURLs = expandDroppedFiles(urls)
        NSLog("[DropZone] processDroppedURLs expandedCount=%d", validURLs.count)
        guard !validURLs.isEmpty else { return }
        guard validURLs.count == 1 || purchaseManager.isPro else {
            statusMessage = "批量压缩需要 DropSqueeze Pro"
            showDropZoneNotice(statusMessage)
            requestPro(for: .batchCompression)
            return
        }
        let overrideProfile = resolvedDropProfileOverride(modifierMode: modifierMode)
        dropRequestCount += 1
        dropAcceptedHandler?()
        let batchID = UUID()
        manualQueueBatches[batchID] = ManualQueueBatch(remainingCount: validURLs.count)
        let queueItems = validURLs.map { file in
            let id = UUID()
            let structuredOutputDir: URL?
            if !settings.replaceOriginalByDefault, settings.preserveFolderStructure, let rel = file.relativeSubdirectory {
                let rootDir: URL
                if let outputFolderURL {
                    rootDir = outputFolderURL.appendingPathComponent(file.securityScopeURL.lastPathComponent + "_compressed", isDirectory: true)
                } else {
                    rootDir = file.securityScopeURL.appendingPathComponent("Compressed", isDirectory: true)
                }
                structuredOutputDir = rel.isEmpty ? rootDir : rootDir.appendingPathComponent(rel, isDirectory: true)
            } else {
                structuredOutputDir = nil
            }
            queueJobs.append(CompressionQueueJob(
                id: id,
                url: file.url,
                securityScopeURL: file.securityScopeURL,
                state: .queued,
                profileIdentifier: CompressionProfileReference.currentIdentifier,
                profileOverride: overrideProfile,
                customOutputDirectory: structuredOutputDir
            ))
            return ManualQueueItem(
                id: id,
                batchID: batchID,
                url: file.url,
                securityScopeURL: file.securityScopeURL,
                profileOverride: overrideProfile,
                customOutputDirectory: structuredOutputDir
            )
        }
        manualFileQueue.append(contentsOf: queueItems)
        trimQueueHistory()
        queuedFileCount = manualFileQueue.count
        guard !isManualQueueRunning else { return }
        isManualQueuePaused = false
        isManualQueueRunning = true
        Task { await drainManualQueue() }
    }

    private func resolvedDropProfileOverride(modifierMode: DropModifierMode) -> SavedCompressionProfile? {
        switch modifierMode {
        case .standard:
            return nil
        case .aggressive:
            return SavedCompressionProfile(
                name: "Aggressive",
                imageResizePreset: .max1920,
                imageQuality: 0.65,
                imageFileOutputFormat: settings.imageFileOutputFormat,
                stripImageMetadata: true,
                videoOutputPreset: .standard720p,
                videoCodecPreference: settings.videoCodecPreference,
                videoBitrateTarget: .economy,
                videoFrameRate: settings.videoFrameRate,
                videoIncludesAudio: settings.videoIncludesAudio
            )
        case .highFidelity:
            return SavedCompressionProfile(
                name: "High Fidelity",
                imageResizePreset: .original,
                imageQuality: 0.94,
                imageFileOutputFormat: .original,
                stripImageMetadata: false,
                videoOutputPreset: .high1080p,
                videoCodecPreference: settings.videoCodecPreference,
                videoBitrateTarget: .automatic,
                videoFrameRate: .original,
                videoIncludesAudio: true
            )
        }
    }

    func pauseManualQueue() {
        guard isManualQueueRunning else { return }
        isManualQueuePaused = true
        statusMessage = "队列已暂停"
    }

    func resumeManualQueue() {
        guard isManualQueueRunning else { return }
        isManualQueuePaused = false
        statusMessage = "继续处理队列"
    }

    func removeQueuedJob(_ id: UUID) {
        guard let index = manualFileQueue.firstIndex(where: { $0.id == id }) else { return }
        let item = manualFileQueue.remove(at: index)
        updateQueueJob(id) {
            $0.state = .cancelled
            $0.finishedAt = Date()
            $0.detail = "已从队列移除"
            $0.localizedDetail = nil
        }
        queuedFileCount = manualFileQueue.count
        completeManualQueueItem(item, outcome: nil)
        updateQueueEstimate()
    }

    func setQueueJobProfile(_ id: UUID, identifier: String) {
        guard let job = queueJobs.first(where: { $0.id == id }), job.state == .queued else { return }
        guard let selection = QueueProfileChoice.resolve(identifier, savedProfiles: settings.savedProfiles) else { return }

        updateQueueJob(id) {
            $0.profileIdentifier = selection.identifier
            $0.profileOverride = selection.profile
        }
        if let index = manualFileQueue.firstIndex(where: { $0.id == id }) {
            manualFileQueue[index].profileOverride = selection.profile
        }
    }

    func retryQueueJob(_ id: UUID) {
        guard let job = queueJobs.first(where: { $0.id == id }),
              job.state == .skipped || job.state == .cancelled,
              !manualFileQueue.contains(where: { $0.id == id }) else { return }
        let batchID = UUID()
        manualQueueBatches[batchID] = ManualQueueBatch(remainingCount: 1)
        manualFileQueue.append(ManualQueueItem(
            id: job.id,
            batchID: batchID,
            url: job.url,
            securityScopeURL: job.securityScopeURL,
            profileOverride: job.profileOverride,
            customOutputDirectory: job.customOutputDirectory
        ))
        updateQueueJob(id) {
            $0.state = .queued
            $0.progress = nil
            $0.detail = "等待重试"
            $0.localizedDetail = nil
            $0.startedAt = nil
            $0.finishedAt = nil
        }
        queuedFileCount = manualFileQueue.count
        if !isManualQueueRunning {
            isManualQueuePaused = false
            isManualQueueRunning = true
            Task { await drainManualQueue() }
        }
        updateQueueEstimate()
    }

    func stopManualQueue() {
        guard isManualQueueRunning else { return }
        manualQueueGeneration = UUID()
        isManualQueuePaused = false
        let pendingItems = manualFileQueue
        manualFileQueue.removeAll()
        queuedFileCount = 0
        for item in pendingItems {
            updateQueueJob(item.id) {
                $0.state = .cancelled
                $0.finishedAt = Date()
                $0.detail = "剩余任务已停止"
                $0.localizedDetail = nil
            }
            completeManualQueueItem(item, outcome: nil)
        }
        isManualQueuePaused = false
        if activeFileSource == .manualDrop { activeVideoCancellation?.cancel() }
        statusMessage = "已停止剩余压缩任务"
        updateQueueEstimate()
    }

    func clearFinishedQueueJobs() {
        queueJobs.removeAll { $0.state != .queued && $0.state != .processing }
    }

    private func drainManualQueue() async {
        while true {
            guard !manualFileQueue.isEmpty else { break }
            while isManualQueuePaused && !manualFileQueue.isEmpty {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard !manualFileQueue.isEmpty else { break }
            let item = manualFileQueue.removeFirst()
            queuedFileCount = manualFileQueue.count
            updateQueueJob(item.id) {
                $0.state = .processing
                $0.startedAt = Date()
                $0.progress = nil
                $0.detail = nil
                $0.localizedDetail = nil
            }
            updateQueueEstimate()
            let startedAt = Date()
            let generation = manualQueueGeneration
            setStatus("正在压缩：%@", .text(item.url.lastPathComponent))
            let result = await processFile(
                item.url,
                source: .manualDrop,
                notifyOnSuccess: false,
                securityScopeURL: item.securityScopeURL,
                profileOverride: item.profileOverride,
                customOutputDirectory: item.customOutputDirectory,
                replaceShelfItemID: item.replaceItemID,
                preserveShelfOrderIndex: item.preserveShelfOrderIndex,
                suppressShelfAutoReplace: item.suppressShelfAutoReplace,
                shouldStart: { self.manualQueueGeneration == generation },
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in self?.updateQueueProgress(item.id, progress: progress) }
                }
            )
            let outcome = result.outcome
            let cancelled: Bool
            if case .cancelled = result { cancelled = true } else { cancelled = false }
            let finishedStatus = statusText
            let detailProvider: (@MainActor () -> String)?
            if cancelled {
                detailProvider = nil
            } else if let outcome {
                if outcome.didConvertFormat && outcome.resultBytes >= outcome.originalBytes {
                    if outcome.resultBytes == outcome.originalBytes {
                        detailProvider = { L10n.tr("格式转换 · 体积不变") }
                    } else {
                        let increase = formattedSize(outcome.resultBytes - outcome.originalBytes)
                        detailProvider = { L10n.tr("格式转换 · 增加 %@", increase) }
                    }
                } else {
                    let savedSize = formattedSize(max(0, outcome.originalBytes - outcome.resultBytes))
                    detailProvider = { L10n.tr("节省 %@", savedSize) }
                }
            } else {
                detailProvider = { Self.localizedStatus(finishedStatus) }
            }
            updateQueueJob(item.id) { job in
                job.state = outcome != nil ? .completed : (cancelled ? .cancelled : .skipped)
                job.finishedAt = Date()
                job.progress = outcome == nil ? nil : 1
                job.detail = cancelled ? "已取消" : nil
                job.localizedDetail = detailProvider
            }
            completedQueueDurations.append(Date().timeIntervalSince(startedAt))
            completedQueueDurations = Array(completedQueueDurations.suffix(20))
            completeManualQueueItem(item, outcome: outcome)
            trimQueueHistory()
            updateQueueEstimate()
        }
        isManualQueueRunning = false
        isManualQueuePaused = false
        estimatedQueueRemainingSeconds = nil
        if currentFileName == nil { currentProgress = nil }
        queueJobs.removeAll { $0.state == .completed }
    }

    private func expandDroppedFiles(_ urls: [URL]) -> [DroppedMediaFile] {
        let results = BatchMediaFileScanner.expand(urls)
        if results.count == BatchMediaFileScanner.defaultMaximumFiles {
            setStatus("已加入前 %d 个支持的文件；超出部分未加入队列", .integer(BatchMediaFileScanner.defaultMaximumFiles))
        } else if results.isEmpty {
            statusMessage = "没有找到支持的图片、视频或 PDF 文件"
            showDropZoneNotice(statusMessage)
            NSLog("[DropZone] expandDroppedFiles found 0 supported files from %@",
                  urls.map(\.absoluteString).joined(separator: ", "))
        }
        return results
    }

    private func updateQueueJob(_ id: UUID, update: (inout CompressionQueueJob) -> Void) {
        guard let index = queueJobs.firstIndex(where: { $0.id == id }) else { return }
        update(&queueJobs[index])
    }

    private func updateQueueProgress(_ id: UUID, progress: Double) {
        updateQueueJob(id) { $0.progress = min(1, max(0, progress)) }
        updateQueueEstimate()
    }

    private func updateQueueEstimate() {
        guard isManualQueueRunning else {
            estimatedQueueRemainingSeconds = nil
            return
        }
        let averageDuration = completedQueueDurations.isEmpty
            ? 45.0
            : completedQueueDurations.reduce(0, +) / Double(completedQueueDurations.count)
        let active = queueJobs.first(where: { $0.state == .processing })
        let activeRemaining: TimeInterval
        if let active, let startedAt = active.startedAt, let progress = active.progress, progress > 0.02 {
            activeRemaining = max(0, Date().timeIntervalSince(startedAt) * (1 - progress) / progress)
        } else if active != nil {
            activeRemaining = averageDuration
        } else {
            activeRemaining = 0
        }
        estimatedQueueRemainingSeconds = activeRemaining + averageDuration * Double(queuedFileCount)
    }

    private func trimQueueHistory() {
        guard queueJobs.count > 80 else { return }
        let pendingIDs = Set(manualFileQueue.map(\.id))
        let active = queueJobs.filter { $0.state == .processing || pendingIDs.contains($0.id) }
        let completed = queueJobs.filter { $0.state != .processing && !pendingIDs.contains($0.id) }
        queueJobs = Array(completed.suffix(40)) + active
    }

    private func completeManualQueueItem(_ item: ManualQueueItem, outcome: FileCompressionOutcome?) {
        guard var batch = manualQueueBatches[item.batchID] else { return }
        if let outcome { batch.outcomes.append(outcome) }
        batch.remainingCount = max(0, batch.remainingCount - 1)
        if batch.remainingCount == 0 {
            notifyFileCompression(batch.outcomes)
            manualQueueBatches.removeValue(forKey: item.batchID)
        } else {
            manualQueueBatches[item.batchID] = batch
        }
    }

    func compressShortcutFiles(
        _ urls: [URL],
        profileIdentifier: String = CompressionProfileReference.currentIdentifier,
        videoPresetOverride: VideoOutputPreset? = nil,
        maximumVideoSizeMB: Int? = nil,
        maximumImageSizeMB: Double? = nil,
        outputDestination: CompressionOutputDestination = .appDefault
    ) async throws -> [URL] {
        var seenPaths = Set<String>()
        let validURLs = urls.filter { url in
            url.isFileURL && seenPaths.insert(url.standardizedFileURL.path).inserted
        }
        guard !validURLs.isEmpty else { throw ShortcutCompressionError.noSupportedFiles }
        guard maximumVideoSizeMB.map({ (1...5_000).contains($0) }) ?? true else {
            throw ShortcutCompressionError.invalidMaximumSize
        }
        guard maximumImageSizeMB.map({ ImageOutputSizeLimit.bytes(for: $0) != nil }) ?? true else {
            throw ShortcutCompressionError.invalidMaximumSize
        }
        let selectedProfile = CompressionProfileReference.isCurrent(profileIdentifier)
            ? nil
            : CompressionProfileReference.resolve(profileIdentifier, savedProfiles: settings.savedProfiles)
        guard CompressionProfileReference.isCurrent(profileIdentifier) || selectedProfile != nil else {
            throw ShortcutCompressionError.selectedProfileUnavailable
        }
        await purchaseManager.refreshEntitlements()
        guard validURLs.count == 1 || purchaseManager.isPro else {
            requestPro(for: .batchCompression)
            throw ShortcutCompressionError.batchRequiresPro
        }
        guard !validURLs.contains(where: { $0.pathExtension.lowercased() == "pdf" }) || purchaseManager.isPro else {
            requestPro(for: .pdfCompression)
            throw ShortcutCompressionError.pdfRequiresPro
        }
        let shortcutContainsImage = validURLs.contains { url in
            let startedAccess = url.startAccessingSecurityScopedResource()
            defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
            guard BatchMediaFileScanner.isRegularInput(url) else { return false }
            return SVGCompressor.isSVG(url: url)
                || ImageCompressor.detectedTypeIdentifier(at: url) != nil
                || ImageCompressor.typeIdentifier(forFileExtension: url.pathExtension) != nil
        }
        let shortcutContainsGIFEligibleVideo = validURLs.contains { $0.pathExtension.lowercased() == "mov" }
        let selectedImageFormat = selectedProfile?.imageFileOutputFormat ?? settings.imageFileOutputFormat
        let selectedRetinaDownscale = selectedProfile?.retinaDownscaleEnabled ?? settings.retinaDownscaleEnabled
        let selectedGIFConversion = selectedProfile?.gifConversionEnabled ?? settings.gifConversionEnabled
        let requiredFeature: ProFeature? = shortcutContainsImage && selectedImageFormat == .webP
            ? .fileWebPOutput
            : (shortcutContainsImage && selectedRetinaDownscale
                ? .retinaDownscale
                : (shortcutContainsGIFEligibleVideo && selectedGIFConversion ? .gifConversion : nil))
        if let feature = requiredFeature, !purchaseManager.isPro {
            requestPro(for: .feature(feature))
            throw ShortcutCompressionError.selectedFeatureRequiresPro
        }
        if shortcutContainsImage,
           let typeIdentifier = selectedImageFormat.typeIdentifier,
           !ImageCompressor.encodingAvailable(for: typeIdentifier) {
            throw ShortcutCompressionError.noSupportedFiles
        }

        var outcomes: [FileCompressionOutcome] = []
        for url in validURLs {
            if let outcome = await processFile(
                url,
                source: .shortcut,
                reportStatus: false,
                notifyOnSuccess: false,
                videoPresetOverride: videoPresetOverride,
                profileOverride: selectedProfile,
                maximumVideoSizeMBOverride: maximumVideoSizeMB,
                maximumImageSizeMBOverride: maximumImageSizeMB,
                outputDestinationOverride: outputDestination
            ).outcome {
                outcomes.append(outcome)
            }
        }
        guard !outcomes.isEmpty else { throw ShortcutCompressionError.noSupportedFiles }
        notifyFileCompression(outcomes)
        return outcomes.map(\.outputURL)
    }

    func shortcutProfile(identifier: String) -> SavedCompressionProfile? {
        CompressionProfileReference.resolve(identifier, savedProfiles: settings.savedProfiles)
    }

    func requestPro(for reason: PaywallReason) {
        guard let showPaywallHandler else { return }
        reviewPromptTracker.cancelPendingPrompt()
        paywallRequest = PaywallRequest(reason: reason, weeklySavedBytes: usageTracker.weeklySavedBytes)
        showPaywallHandler()
    }

    func dismissPaywall() {
        paywallRequest = nil
    }

    func requestVideoQuickEdit() {
        showVideoQuickEditHandler?()
    }

    func requestComparison(for item: HistoryItem) {
        showComparisonHandler?(item)
    }

    func requestSavingsCard() {
        showSavingsCardHandler?()
    }

    func requestPrivacyPolicy() {
        showPrivacyPolicyHandler?()
    }

    func clearHistory() {
        history = []
        clearRecognizedText()
        defaults.removeObject(forKey: historyKey)
        pruneCaches()
        statusMessage = "本地压缩历史已清除"
    }

    private var activeShelfProtectedURLs: Set<URL> {
        Set(dropShelfItems.compactMap(\.resolvedOutputURL))
    }

    func refreshCacheSize() {
        let manager = cacheManager
        Task.detached(priority: .utility) {
            let bytes = manager.totalCacheBytes()
            await MainActor.run { [weak self] in
                self?.cacheSizeBytes = bytes
            }
        }
    }

    func pruneCaches(clearUndoBackups: Bool = false) {
        let manager = cacheManager
        let policy = settings.cacheRetentionPolicy
        let maxBytes = settings.cacheMaxSizeMB.bytes
        let protected = activeShelfProtectedURLs
        Task.detached(priority: .utility) {
            _ = manager.prune(
                policy: policy,
                maxBytes: maxBytes,
                protectedURLs: protected,
                clearUndoBackups: clearUndoBackups
            )
            let remaining = manager.totalCacheBytes()
            await MainActor.run { [weak self] in
                self?.cacheSizeBytes = remaining
            }
        }
    }

    func setCacheRetentionPolicy(_ policy: CacheRetentionPolicy) {
        settings.setCacheRetentionPolicy(policy)
        pruneCaches()
    }

    func setCacheMaxSizeMB(_ limit: CacheSizeLimit) {
        settings.setCacheMaxSizeMB(limit)
        pruneCaches()
    }

    func clearAllCaches() {
        // Only an in-progress shelf recompression owns the shared video cancellation token here.
        // Clearing caches while a manual drop video is encoding must not abort that job.
        let cancellingShelfRecompress = isRecompressingShelf
        shelfRecompressGeneration = UUID()
        if cancellingShelfRecompress {
            activeVideoCancellation?.cancel()
        }
        shelfRecompressTask?.cancel()
        shelfRecompressTask = nil
        isRecompressingShelf = false
        dropShelfUndoRecords.removeAll()

        let manager = cacheManager
        let removedShelfItems = dropShelfItems.filter { item in
            guard let outputURL = item.resolvedOutputURL else { return false }
            return manager.isInsideShelfStaging(outputURL)
        }
        if !removedShelfItems.isEmpty {
            let removedIDs = Set(removedShelfItems.map(\.id))
            replacedShelfItemIDs.subtract(removedIDs)
            for id in removedIDs {
                dropShelfSourceAccess.removeValue(forKey: id)
            }
            dropShelfItems.removeAll { removedIDs.contains($0.id) }
        }

        let protected = activeShelfProtectedURLs
        let includeActiveTemp = !isProcessing && !isManualQueueRunning
        Task.detached(priority: .utility) {
            let freed = manager.clearAllCaches(protectedURLs: protected, includeActiveTempEntries: includeActiveTemp)
            let remaining = manager.totalCacheBytes()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.cacheSizeBytes = remaining
                if freed > 0 {
                    self.setStatus("已清理缓存，释放 %@", .text(self.formattedSize(freed)))
                } else {
                    self.statusMessage = "临时缓存已清空"
                }
            }
        }
    }

    func copyLatestRecognizedText() {
        guard let text = latestRecognizedText, !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func recognizeAndCopyText(for item: HistoryItem) async {
        guard item.kind == .imageFile, let url = item.resolvedOutputURL else { return }
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        let startedAccess = url.startAccessingSecurityScopedResource()
        defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
        guard BatchMediaFileScanner.isRegularInput(url),
              let text = await VisionTextExtractor.shared.extractText(from: url),
              !Task.isCancelled, pasteboard.changeCount == changeCount,
              history.contains(where: { $0.id == item.id }) else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func clearRecognizedText() {
        recognitionTask?.cancel()
        recognitionTask = nil
        latestRecognizedText = nil
    }

    private func recognizeLatestText(_ extract: @escaping @MainActor () async -> String?) {
        clearRecognizedText()
        recognitionTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let text = await extract()
            guard !Task.isCancelled else { return }
            self?.latestRecognizedText = text
        }
    }

    func openOutput(for item: HistoryItem) {
        withOutputAccess(for: item) { _ = NSWorkspace.shared.open($0) }
    }

    func revealOutput(for item: HistoryItem) {
        withOutputAccess(for: item) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    private func withOutputAccess(for item: HistoryItem, perform: (URL) -> Void) {
        guard let url = item.resolvedOutputURL else {
            statusMessage = "压缩结果已移动或删除"
            return
        }
        let startedAccess = url.startAccessingSecurityScopedResource()
        defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else {
            statusMessage = "压缩结果已移动或删除"
            return
        }
        perform(url)
    }

    func undoClipboardCompression(notificationID: UUID? = nil) {
        guard let undoAction else { return }
        if let notificationID, notificationID != undoActionID {
            statusMessage = "这条撤销通知已过期"
            return
        }
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount == undoAction.changeCount else {
            self.undoAction = nil
            undoActionID = nil
            canUndoClipboardCompression = false
            statusMessage = "剪贴板内容已变化，无法撤销"
            return
        }

        pasteboard.clearContents()
        let didRestore: Bool
        switch undoAction {
        case .image(let data, let typeIdentifier, _):
            let item = NSPasteboardItem()
            item.setData(data, forType: NSPasteboard.PasteboardType(typeIdentifier))
            item.setData(Data([1]), forType: ClipboardMonitor.processedPasteboardType)
            didRestore = pasteboard.writeObjects([item])
        case .files(let urls, _):
            didRestore = pasteboard.writeObjects(filePasteboardItems(for: urls))
        }
        guard didRestore else {
            self.undoAction = nil
            undoActionID = nil
            canUndoClipboardCompression = false
            statusMessage = "无法还原剪贴板"
            return
        }
        self.undoAction = nil
        undoActionID = nil
        canUndoClipboardCompression = false
        statusMessage = "已还原剪贴板"
    }

    func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func toggleDropZone() {
        if isDropZoneVisible { hideDropZoneHandler?() } else { showDropZoneHandler?() }
    }

    func setDropZoneVisible(_ isVisible: Bool) {
        isDropZoneVisible = isVisible
        UserDefaults.standard.set(isVisible, forKey: "DropSqueeze.DropZoneVisible")
    }

    var isDropZoneCurrentlyPresented: Bool {
        isDropZoneVisible || (dropZoneIsPresentedProvider?() == true)
    }

    var dropShelfValidOutputURLs: [URL] {
        dropShelfItems.compactMap { item in
            guard let url = item.resolvedOutputURL else { return nil }
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    var dropShelfTotalOriginalBytes: Int64 {
        dropShelfItems.reduce(0) { $0 + $1.originalBytes }
    }

    var dropShelfTotalResultBytes: Int64 {
        dropShelfItems.reduce(0) { $0 + $1.resultBytes }
    }

    var dropShelfTotalSavedBytes: Int64 {
        dropShelfItems.reduce(0) { $0 + $1.savedBytes }
    }

    var dropShelfSavingPercent: Int {
        savingPercent(originalBytes: dropShelfTotalOriginalBytes, resultBytes: dropShelfTotalResultBytes)
    }

    func savingPercent(for item: HistoryItem) -> Int {
        savingPercent(originalBytes: item.originalBytes, resultBytes: item.resultBytes)
    }

    var activeProcessingThumbnailURL: URL? {
        queueJobs.first(where: { $0.state == .processing })?.url
    }

    func clearDropShelf() {
        shelfRecompressGeneration = UUID()
        activeVideoCancellation?.cancel()
        shelfRecompressTask?.cancel()
        shelfRecompressTask = nil
        isRecompressingShelf = false
        clearAllDropShelfUndoBackups()
        dropShelfSourceAccess.removeAll()
        let stagingOutputs = dropShelfItems.compactMap(\.resolvedOutputURL).filter { cacheManager.isInsideShelfStaging($0) }
        dropShelfItems.removeAll()
        clearDropZoneNotice()
        for url in stagingOutputs {
            try? FileManager.default.removeItem(at: url)
        }
        pruneCaches()
    }

    private var dropShelfStagingDirectory: URL? {
        cacheManager.ensureShelfStagingDirectory()
    }

    private var dropShelfUndoDirectory: URL? {
        cacheManager.ensureUndoBackupDirectory()
    }

    private func showDropZoneNotice(_ message: String) {
        dropZoneNoticeWorkItem?.cancel()
        dropZoneNotice = message
        let work = DispatchWorkItem { [weak self] in
            self?.dropZoneNotice = nil
        }
        dropZoneNoticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    private func clearDropZoneNotice() {
        dropZoneNoticeWorkItem?.cancel()
        dropZoneNoticeWorkItem = nil
        dropZoneNotice = nil
    }

    func setDropShelfItemsForTesting(_ items: [HistoryItem]) {
        dropShelfItems = items
    }

    func removeDropShelfItem(_ item: HistoryItem) {
        clearDropShelfUndoBackup(for: item.id)
        dropShelfSourceAccess.removeValue(forKey: item.id)
        dropShelfItems.removeAll { $0.id == item.id }
        if let outputURL = item.resolvedOutputURL, cacheManager.isInsideShelfStaging(outputURL) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        refreshCacheSize()
    }

    @discardableResult
    func copyOutputFilesToPasteboard(_ items: [HistoryItem]) -> Bool {
        let urls = items.compactMap { item -> URL? in
            guard let url = item.resolvedOutputURL else { return nil }
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        guard !urls.isEmpty else {
            statusMessage = "压缩结果已移动或删除"
            return false
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects(filePasteboardItems(for: urls)) else {
            statusMessage = "无法将内容放回剪贴板"
            return false
        }
        if urls.count == 1, let first = urls.first {
            setStatus("已复制文件：%@", .text(first.lastPathComponent))
        } else {
            setStatus("已复制 %d 个文件", .integer(urls.count))
        }
        return true
    }

    enum RevealTarget: Equatable {
        case selectFiles([URL])
        case openDirectory(URL)
    }

    static func revealTarget(
        for urls: [URL],
        scopedDirectories: [URL],
        outputFolderURL: URL?,
        stagingDirectory: URL?
    ) -> RevealTarget? {
        let normalizedURLs = urls.map(\.standardizedFileURL)
        guard !normalizedURLs.isEmpty else { return nil }
        if normalizedURLs.count == 1 {
            return .selectFiles(normalizedURLs)
        }

        let uniqueParents = Set(normalizedURLs.map { $0.deletingLastPathComponent() })
        if uniqueParents.count == 1 {
            return .selectFiles(normalizedURLs)
        }

        let parentComponents = uniqueParents.map(\.pathComponents)
        if let firstComponents = parentComponents.first {
            var commonCount = firstComponents.count
            for components in parentComponents.dropFirst() {
                commonCount = min(commonCount, components.count)
                var idx = 0
                while idx < commonCount && firstComponents[idx] == components[idx] {
                    idx += 1
                }
                commonCount = idx
            }

            if commonCount > 1 {
                let commonPath = NSString.path(withComponents: Array(firstComponents.prefix(commonCount)))
                let commonDir = URL(fileURLWithPath: commonPath, isDirectory: true).standardizedFileURL
                if commonDir.path != "/", FileManager.default.fileExists(atPath: commonDir.path) {
                    func isSameOrDescendant(_ dir: URL, of root: URL) -> Bool {
                        let dirComponents = dir.standardizedFileURL.pathComponents
                        let rootComponents = root.standardizedFileURL.pathComponents
                        guard dirComponents.count >= rootComponents.count else { return false }
                        return Array(dirComponents.prefix(rootComponents.count)) == rootComponents
                    }

                    let uniqueScopedDirs = Set(scopedDirectories.map(\.standardizedFileURL))
                    let matchesScopedRoot = uniqueScopedDirs.count == 1
                        && uniqueScopedDirs.first.map { isSameOrDescendant(commonDir, of: $0) } == true
                    let matchesOutputFolder = outputFolderURL.map { isSameOrDescendant(commonDir, of: $0) } == true
                    let matchesStaging = stagingDirectory.map { isSameOrDescendant(commonDir, of: $0) } == true

                    if matchesScopedRoot || matchesOutputFolder || matchesStaging {
                        return .openDirectory(commonDir)
                    }
                }
            }
        }

        return .selectFiles(normalizedURLs)
    }

    func revealOutputFiles(_ items: [HistoryItem]) {
        let urls = items.compactMap { item -> URL? in
            guard let url = item.resolvedOutputURL else { return nil }
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        guard !urls.isEmpty else {
            statusMessage = "压缩结果已移动或删除"
            return
        }

        let scopedDirs = items.compactMap { item -> URL? in
            guard let scopeURL = dropShelfSourceAccess[item.id]?.securityScopeURL else { return nil }
            let started = scopeURL.startAccessingSecurityScopedResource()
            defer { if started { scopeURL.stopAccessingSecurityScopedResource() } }
            let isDir = (try? scopeURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            return isDir ? scopeURL : nil
        }

        guard let target = Self.revealTarget(
            for: urls,
            scopedDirectories: scopedDirs,
            outputFolderURL: outputFolderURL,
            stagingDirectory: dropShelfStagingDirectory
        ) else {
            return
        }

        switch target {
        case .selectFiles(let fileURLs):
            NSWorkspace.shared.activateFileViewerSelecting(fileURLs)
        case .openDirectory(let dirURL):
            let started = dirURL.startAccessingSecurityScopedResource()
            defer { if started { dirURL.stopAccessingSecurityScopedResource() } }
            NSWorkspace.shared.open(dirURL)
        }
    }

    func canQuickAdjust(_ item: HistoryItem) -> Bool {
        guard item.kind == .imageFile, let url = item.resolvedOutputURL else { return false }
        let ext = url.pathExtension.lowercased()
        guard ext != "svg" else { return false }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return ImageCompressor.typeIdentifier(forFileExtension: ext) != nil
            || ImageCompressor.detectedTypeIdentifier(at: url) != nil
    }

    func downscaleShelfItem(_ item: HistoryItem) {
        Task { await quickAdjustImageItem(item, scaleFactor: 0.5, jpegQuality: settings.imageQuality) }
    }

    func recompressShelfItem(_ item: HistoryItem) {
        Task { await quickAdjustImageItem(item, scaleFactor: nil, jpegQuality: 0.62) }
    }

    func chooseFilesForDropZone() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = purchaseManager.isPro
        panel.allowedContentTypes = [.image, .movie, .pdf, .svg]
        panel.prompt = L10n.tr("压缩")
        panel.begin { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.processDroppedURLs(panel.urls)
            }
        }
    }

    func pasteFromClipboardIntoDropZone() {
        guard let payload = ClipboardMonitor.currentPayload() else {
            statusMessage = "剪贴板中没有可压缩的图片或文件"
            return
        }
        switch payload {
        case .files(let urls, _):
            processDroppedURLs(urls)
        case .image:
            compressClipboardNow(aggressive: false)
        }
    }

    func applyScenarioAndRecompressIfNeeded(_ scenario: CompressionScenario) {
        let previous = settings.activeScenario
        applyCompressionScenario(scenario)
        guard settings.activeScenario == scenario || previous != settings.activeScenario else { return }
        recompressShelfWithCurrentSettings()
    }

    func applySavedProfileAndRecompressIfNeeded(_ profile: SavedCompressionProfile) {
        guard applySavedProfile(profile) else { return }
        recompressShelfWithCurrentSettings()
    }

    func toggleVideoAudioAndRecompressIfNeeded() {
        settings.setVideoIncludesAudio(!settings.videoIncludesAudio)
        recompressShelfWithCurrentSettings()
    }

    func toggleStripMetadataAndRecompressIfNeeded() {
        settings.setStripImageMetadata(!settings.stripImageMetadata)
        recompressShelfWithCurrentSettings()
    }

    func recompressShelfWithCurrentSettings() {
        guard !dropShelfItems.isEmpty, !isManualQueueRunning else { return }
        let previousTask = shelfRecompressTask
        previousTask?.cancel()
        activeVideoCancellation?.cancel()
        let generation = UUID()
        shelfRecompressGeneration = generation

        shelfRecompressTask = Task { [weak self] in
            await previousTask?.value
            guard let self else { return }
            guard !Task.isCancelled, self.shelfRecompressGeneration == generation else { return }
            self.isRecompressingShelf = true
            defer {
                if self.shelfRecompressGeneration == generation {
                    self.isRecompressingShelf = false
                }
            }

            let currentItems = self.dropShelfItems
            for (index, item) in currentItems.enumerated() {
                guard !Task.isCancelled, self.shelfRecompressGeneration == generation else { break }
                let sourceAccess = self.dropShelfSourceAccess[item.id]
                guard let sourceURL = sourceAccess?.sourceURL ?? item.resolvedSourceURL else { continue }
                let scopeURL = sourceAccess?.securityScopeURL ?? sourceURL
                let oldOutputURL = item.resolvedOutputURL

                if let existingUndo = self.dropShelfUndoRecords[item.id],
                   FileManager.default.fileExists(atPath: existingUndo.backupURL.path) {
                    let result = await self.processFile(
                        sourceURL,
                        source: .manualDrop,
                        reportStatus: true,
                        notifyOnSuccess: false,
                        securityScopeURL: scopeURL,
                        customOutputDirectory: self.dropShelfStagingDirectory,
                        replaceShelfItemID: item.id,
                        preserveShelfOrderIndex: index,
                        suppressShelfAutoReplace: true,
                        overrideInputURL: existingUndo.backupURL,
                        shouldStart: { self.shelfRecompressGeneration == generation }
                    )
                    guard !Task.isCancelled, self.shelfRecompressGeneration == generation else { break }

                    if let outcome = result.outcome {
                        await self.applyRecompressedOutputToReplacedItem(
                            itemID: item.id,
                            newOutputURL: outcome.outputURL,
                            existingUndo: existingUndo,
                            scopeURL: scopeURL
                        )
                    } else if case .unchanged = result {
                        await self.undoReplaceOriginal(for: [item], silent: true)
                    }
                    continue
                }

                let result = await self.processFile(
                    sourceURL,
                    source: .manualDrop,
                    reportStatus: true,
                    notifyOnSuccess: false,
                    securityScopeURL: scopeURL,
                    replaceShelfItemID: item.id,
                    preserveShelfOrderIndex: index,
                    suppressShelfAutoReplace: true,
                    shouldStart: { self.shelfRecompressGeneration == generation }
                )
                guard !Task.isCancelled, self.shelfRecompressGeneration == generation else { break }

                if let outcome = result.outcome,
                   let oldOutputURL,
                   oldOutputURL.standardizedFileURL != outcome.outputURL.standardizedFileURL,
                   oldOutputURL.standardizedFileURL != sourceURL.standardizedFileURL {
                    let startedOld = oldOutputURL.startAccessingSecurityScopedResource()
                    try? FileManager.default.removeItem(at: oldOutputURL)
                    if startedOld { oldOutputURL.stopAccessingSecurityScopedResource() }
                }
            }

            guard !Task.isCancelled, self.shelfRecompressGeneration == generation else { return }
            if self.settings.replaceOriginalByDefault {
                let pendingReplace = self.dropShelfItems.filter { !self.replacedShelfItemIDs.contains($0.id) }
                if !pendingReplace.isEmpty {
                    await self.autoReplaceShelfItemsIfWritable(pendingReplace)
                }
            }
            self.playCompletionFeedback()
        }
    }

    private func applyRecompressedOutputToReplacedItem(
        itemID: UUID,
        newOutputURL: URL,
        existingUndo: DropShelfUndoRecord,
        scopeURL: URL
    ) async {
        let sourceURL = existingUndo.sourceURL
        let parentScopeURL = dropShelfSourceAccess[itemID]?.parentScopeURL
        let startedParentScope = parentScopeURL?.startAccessingSecurityScopedResource() ?? false
        let startedScope = scopeURL.startAccessingSecurityScopedResource()
        let startedSource = sourceURL.standardizedFileURL == scopeURL.standardizedFileURL ? false : sourceURL.startAccessingSecurityScopedResource()
        let startedOldReplaced = existingUndo.replacedOutputURL.standardizedFileURL == sourceURL.standardizedFileURL
            ? false
            : existingUndo.replacedOutputURL.startAccessingSecurityScopedResource()
        defer {
            if startedOldReplaced { existingUndo.replacedOutputURL.stopAccessingSecurityScopedResource() }
            if startedSource { sourceURL.stopAccessingSecurityScopedResource() }
            if startedScope { scopeURL.stopAccessingSecurityScopedResource() }
            if startedParentScope { parentScopeURL?.stopAccessingSecurityScopedResource() }
        }

        let sameExtension = sourceURL.pathExtension.caseInsensitiveCompare(newOutputURL.pathExtension) == .orderedSame
        if sameExtension {
            let parentWritable = FileManager.default.isWritableFile(atPath: sourceURL.deletingLastPathComponent().path)
            var didReplace = false
            if parentWritable {
                if !FileManager.default.fileExists(atPath: sourceURL.path) {
                    if (try? FileManager.default.moveItem(at: newOutputURL, to: sourceURL)) != nil {
                        didReplace = true
                    }
                } else if (try? FileManager.default.replaceItemAt(sourceURL, withItemAt: newOutputURL)) != nil {
                    didReplace = true
                }
            }
            if !didReplace && FileManager.default.isWritableFile(atPath: sourceURL.path) {
                do {
                    try Self.overwriteFileInPlace(target: sourceURL, withContentsOf: newOutputURL)
                    try? FileManager.default.removeItem(at: newOutputURL)
                    didReplace = true
                } catch {
                    try? Self.overwriteFileInPlace(target: sourceURL, withContentsOf: existingUndo.backupURL)
                    didReplace = false
                }
            }
            guard didReplace else { return }
            if existingUndo.originalExtensionChanged,
               existingUndo.replacedOutputURL.standardizedFileURL != sourceURL.standardizedFileURL {
                try? FileManager.default.removeItem(at: existingUndo.replacedOutputURL)
            }
            registerGeneratedOutput(sourceURL)
            dropShelfUndoRecords[itemID] = DropShelfUndoRecord(
                sourceURL: sourceURL,
                backupURL: existingUndo.backupURL,
                replacedOutputURL: sourceURL,
                originalExtensionChanged: false
            )
            replacedShelfItemIDs.insert(itemID)
            updateItemOutputReference(itemID: itemID, newOutputURL: sourceURL)
        } else {
            let parentDir = sourceURL.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: parentDir.path) else { return }
            let targetStem = sourceURL.deletingPathExtension().lastPathComponent
            let newExt = newOutputURL.pathExtension
            let preferredTarget = parentDir.appendingPathComponent("\(targetStem).\(newExt)")
            let canReplacePreferred = existingUndo.originalExtensionChanged
                && existingUndo.replacedOutputURL.standardizedFileURL == preferredTarget.standardizedFileURL

            do {
                let finalURL: URL
                if newOutputURL.standardizedFileURL == preferredTarget.standardizedFileURL {
                    finalURL = newOutputURL
                } else if canReplacePreferred {
                    _ = try FileManager.default.replaceItemAt(preferredTarget, withItemAt: newOutputURL)
                    finalURL = preferredTarget
                } else {
                    finalURL = try SidecarOutput.publish(newOutputURL, to: parentDir, stem: targetStem, tag: "", extension: newExt)
                }

                if existingUndo.originalExtensionChanged {
                    if existingUndo.replacedOutputURL.standardizedFileURL != finalURL.standardizedFileURL {
                        try? FileManager.default.removeItem(at: existingUndo.replacedOutputURL)
                    }
                } else if FileManager.default.fileExists(atPath: sourceURL.path) {
                    do {
                        try FileManager.default.trashItem(at: sourceURL, resultingItemURL: nil)
                    } catch {
                        if finalURL.standardizedFileURL != newOutputURL.standardizedFileURL {
                            if (try? FileManager.default.moveItem(at: finalURL, to: newOutputURL)) == nil {
                                try? FileManager.default.removeItem(at: finalURL)
                            }
                        }
                        throw error
                    }
                }

                registerGeneratedOutput(finalURL)
                dropShelfUndoRecords[itemID] = DropShelfUndoRecord(
                    sourceURL: sourceURL,
                    backupURL: existingUndo.backupURL,
                    replacedOutputURL: finalURL,
                    originalExtensionChanged: true
                )
                replacedShelfItemIDs.insert(itemID)
                updateItemOutputReference(itemID: itemID, newOutputURL: finalURL)
            } catch {
                // Keep staging output and existing undo record intact if replacement failed
            }
        }
    }

    func canReplaceOriginal(_ item: HistoryItem) -> Bool {
        guard item.kind != .clipboardImage, !replacedShelfItemIDs.contains(item.id) else { return false }
        return dropShelfSourceAccess[item.id]?.sourceURL != nil || item.resolvedSourceURL != nil
    }

    func canUndoReplace(_ item: HistoryItem) -> Bool {
        dropShelfUndoRecords[item.id] != nil
    }

    var canReplaceAnyShelfItem: Bool {
        dropShelfItems.contains { canReplaceOriginal($0) }
    }

    var canUndoAnyShelfReplace: Bool {
        dropShelfItems.contains { canUndoReplace($0) }
    }

    func replaceOriginalForShelf() {
        let targets = dropShelfItems.filter { canReplaceOriginal($0) }
        guard !targets.isEmpty else { return }
        Task { _ = await replaceOriginal(for: targets, allowAuthorizationPrompt: true) }
    }

    func undoReplaceForShelf() {
        let targets = dropShelfItems.filter { canUndoReplace($0) }
        guard !targets.isEmpty else { return }
        Task { await undoReplaceOriginal(for: targets, silent: false) }
    }

    @discardableResult
    func replaceOriginal(
        for items: [HistoryItem],
        allowAuthorizationPrompt: Bool = true,
        playFeedback: Bool = true
    ) async -> Bool {
        guard !items.isEmpty else { return false }
        var authorizedParentDirs: [String: URL] = [:]
        var accessedGrantedDirs: [URL] = []
        defer {
            for dir in accessedGrantedDirs {
                dir.stopAccessingSecurityScopedResource()
            }
        }
        var replacedCount = 0
        var deferredFormatChangePrompt = false

        for item in items {
            guard canReplaceOriginal(item) else { continue }
            let access = dropShelfSourceAccess[item.id]
            guard let sourceURL = access?.sourceURL ?? item.resolvedSourceURL,
                  let outputURL = item.resolvedOutputURL else { continue }

            let scopeURL = access?.securityScopeURL ?? sourceURL
            let startedParentScope = access?.parentScopeURL?.startAccessingSecurityScopedResource() ?? false
            let startedSourceScope = scopeURL.startAccessingSecurityScopedResource()
            let startedDirectSource = sourceURL.standardizedFileURL == scopeURL.standardizedFileURL ? false : sourceURL.startAccessingSecurityScopedResource()
            let startedOutput = outputURL.startAccessingSecurityScopedResource()
            defer {
                if startedOutput { outputURL.stopAccessingSecurityScopedResource() }
                if startedDirectSource { sourceURL.stopAccessingSecurityScopedResource() }
                if startedSourceScope { scopeURL.stopAccessingSecurityScopedResource() }
                if startedParentScope { access?.parentScopeURL?.stopAccessingSecurityScopedResource() }
            }

            guard FileManager.default.fileExists(atPath: sourceURL.path),
                  FileManager.default.fileExists(atPath: outputURL.path) else { continue }

            if sourceURL.standardizedFileURL == outputURL.standardizedFileURL {
                continue
            }

            guard let backupURL = makeBackupCopy(of: sourceURL, itemID: item.id) else {
                statusMessage = "无法创建原文件备份，已保留原文件"
                continue
            }

            let sameExtension = sourceURL.pathExtension.caseInsensitiveCompare(outputURL.pathExtension) == .orderedSame
            let sourceParent = sourceURL.deletingLastPathComponent()

            if sameExtension {
                let parentWritable = FileManager.default.isWritableFile(atPath: sourceParent.path)
                var didReplace = false
                if parentWritable {
                    if let _ = try? FileManager.default.replaceItemAt(sourceURL, withItemAt: outputURL) {
                        didReplace = true
                    }
                }
                var preservedBackupOnRecoveryFailure = false
                if !didReplace && FileManager.default.isWritableFile(atPath: sourceURL.path) {
                    do {
                        try Self.overwriteFileInPlace(target: sourceURL, withContentsOf: outputURL)
                        try? FileManager.default.removeItem(at: outputURL)
                        didReplace = true
                    } catch {
                        do {
                            try Self.overwriteFileInPlace(target: sourceURL, withContentsOf: backupURL)
                        } catch {
                            preservedBackupOnRecoveryFailure = true
                            statusMessage = "无法创建原文件备份，已保留原文件"
                        }
                        didReplace = false
                    }
                }
                if !didReplace {
                    if !preservedBackupOnRecoveryFailure {
                        clearDropShelfUndoBackup(for: item.id, deleteFolderOnly: backupURL.deletingLastPathComponent())
                    }
                    continue
                }

                registerGeneratedOutput(sourceURL)
                let record = DropShelfUndoRecord(
                    sourceURL: sourceURL,
                    backupURL: backupURL,
                    replacedOutputURL: sourceURL,
                    originalExtensionChanged: false
                )
                dropShelfUndoRecords[item.id] = record
                replacedShelfItemIDs.insert(item.id)
                updateItemOutputReference(itemID: item.id, newOutputURL: sourceURL)
                CacheManager.removeEmptyCompressedDirectories(
                    containing: outputURL,
                    stopAt: outputFolderURL == nil ? access?.securityScopeURL : nil
                )
                replacedCount += 1
            } else {
                var writableParent: URL?
                if FileManager.default.isWritableFile(atPath: sourceParent.path) {
                    writableParent = sourceParent
                } else if let cached = authorizedParentDirs[sourceParent.standardizedFileURL.path] {
                    writableParent = cached
                } else if allowAuthorizationPrompt {
                    if let granted = requestDirectoryAuthorization(for: sourceParent) {
                        if granted.startAccessingSecurityScopedResource() {
                            accessedGrantedDirs.append(granted)
                        }
                        authorizedParentDirs[sourceParent.standardizedFileURL.path] = granted
                        writableParent = granted
                    } else {
                        clearDropShelfUndoBackup(for: item.id, deleteFolderOnly: backupURL.deletingLastPathComponent())
                        statusMessage = "已取消替换，压缩副本已保留"
                        continue
                    }
                } else {
                    deferredFormatChangePrompt = true
                    clearDropShelfUndoBackup(for: item.id, deleteFolderOnly: backupURL.deletingLastPathComponent())
                    continue
                }

                guard let parentDir = writableParent else {
                    clearDropShelfUndoBackup(for: item.id, deleteFolderOnly: backupURL.deletingLastPathComponent())
                    continue
                }

                if authorizedParentDirs[sourceParent.standardizedFileURL.path] != nil {
                    if var updatedAccess = dropShelfSourceAccess[item.id] {
                        updatedAccess.parentScopeURL = parentDir
                        dropShelfSourceAccess[item.id] = updatedAccess
                    } else {
                        dropShelfSourceAccess[item.id] = DropShelfSourceAccess(
                            sourceURL: sourceURL,
                            securityScopeURL: scopeURL,
                            parentScopeURL: parentDir
                        )
                    }
                }

                let targetStem = sourceURL.deletingPathExtension().lastPathComponent
                let newExt = outputURL.pathExtension
                let preferredTarget = parentDir.appendingPathComponent("\(targetStem).\(newExt)")

                do {
                    let finalURL: URL
                    if outputURL.standardizedFileURL == preferredTarget.standardizedFileURL {
                        finalURL = outputURL
                    } else {
                        finalURL = try SidecarOutput.publish(outputURL, to: parentDir, stem: targetStem, tag: "", extension: newExt)
                    }
                    do {
                        try FileManager.default.trashItem(at: sourceURL, resultingItemURL: nil)
                    } catch {
                        if finalURL.standardizedFileURL != outputURL.standardizedFileURL {
                            if (try? FileManager.default.moveItem(at: finalURL, to: outputURL)) == nil {
                                try? FileManager.default.removeItem(at: finalURL)
                            }
                        }
                        throw error
                    }
                    registerGeneratedOutput(finalURL)
                    let record = DropShelfUndoRecord(
                        sourceURL: sourceURL,
                        backupURL: backupURL,
                        replacedOutputURL: finalURL,
                        originalExtensionChanged: true
                    )
                    dropShelfUndoRecords[item.id] = record
                    replacedShelfItemIDs.insert(item.id)
                    updateItemOutputReference(itemID: item.id, newOutputURL: finalURL)
                    CacheManager.removeEmptyCompressedDirectories(
                        containing: outputURL,
                        stopAt: outputFolderURL == nil ? access?.securityScopeURL : nil
                    )
                    replacedCount += 1
                } catch {
                    clearDropShelfUndoBackup(for: item.id, deleteFolderOnly: backupURL.deletingLastPathComponent())
                }
            }
        }

        if replacedCount > 0 {
            if playFeedback {
                playCompletionFeedback()
            }
            statusMessage = "已替换原文件 · ⌘Z 可撤销"
        } else if deferredFormatChangePrompt {
            statusMessage = "格式变化需授权目录，可点击「替换原文件」完成替换"
            showDropZoneNotice(statusMessage)
        }
        return replacedCount > 0
    }

    func undoReplaceOriginal(for items: [HistoryItem], silent: Bool = false) async {
        var restoredCount = 0
        for item in items {
            guard let record = dropShelfUndoRecords[item.id] else { continue }
            let access = dropShelfSourceAccess[item.id]
            let scopeURL = access?.securityScopeURL ?? record.sourceURL
            let startedParentScope = access?.parentScopeURL?.startAccessingSecurityScopedResource() ?? false
            let startedScope = scopeURL.startAccessingSecurityScopedResource()
            let startedDirectSource = record.sourceURL.standardizedFileURL == scopeURL.standardizedFileURL ? false : record.sourceURL.startAccessingSecurityScopedResource()
            let startedReplaced = record.replacedOutputURL.standardizedFileURL == record.sourceURL.standardizedFileURL ? false : record.replacedOutputURL.startAccessingSecurityScopedResource()
            defer {
                if startedReplaced { record.replacedOutputURL.stopAccessingSecurityScopedResource() }
                if startedDirectSource { record.sourceURL.stopAccessingSecurityScopedResource() }
                if startedScope { scopeURL.stopAccessingSecurityScopedResource() }
                if startedParentScope { access?.parentScopeURL?.stopAccessingSecurityScopedResource() }
            }

            guard FileManager.default.fileExists(atPath: record.backupURL.path) else { continue }

            do {
                if record.originalExtensionChanged {
                    let parentDir = record.sourceURL.deletingLastPathComponent()
                    let tempRestore = parentDir.appendingPathComponent(".dropsqueeze-restore-\(UUID().uuidString).tmp")
                    try FileManager.default.copyItem(at: record.backupURL, to: tempRestore)
                    defer { try? FileManager.default.removeItem(at: tempRestore) }
                    if FileManager.default.fileExists(atPath: record.sourceURL.path) {
                        _ = try FileManager.default.replaceItemAt(record.sourceURL, withItemAt: tempRestore)
                    } else {
                        try FileManager.default.moveItem(at: tempRestore, to: record.sourceURL)
                    }
                } else {
                    try Self.overwriteFileInPlace(target: record.sourceURL, withContentsOf: record.backupURL)
                }

                var stagingCopyURL: URL?
                if let stagingDir = dropShelfStagingDirectory {
                    let stem = record.replacedOutputURL.deletingPathExtension().lastPathComponent
                    let ext = record.replacedOutputURL.pathExtension
                    if record.originalExtensionChanged {
                        if let moved = try? SidecarOutput.publish(record.replacedOutputURL, to: stagingDir, stem: stem, tag: "", extension: ext) {
                            stagingCopyURL = moved
                        }
                    } else {
                        let tempCopy = stagingDir.appendingPathComponent(".dropsqueeze-\(UUID().uuidString).tmp")
                        if (try? FileManager.default.copyItem(at: record.sourceURL, to: tempCopy)) != nil {
                            if let published = try? SidecarOutput.publish(tempCopy, to: stagingDir, stem: stem, tag: "", extension: ext) {
                                stagingCopyURL = published
                            } else {
                                try? FileManager.default.removeItem(at: tempCopy)
                            }
                        }
                    }
                }

                registerGeneratedOutput(record.sourceURL)
                clearDropShelfUndoBackup(for: item.id, deleteFolderOnly: record.backupURL.deletingLastPathComponent())
                replacedShelfItemIDs.remove(item.id)
                if let stagingCopyURL {
                    updateItemOutputReference(itemID: item.id, newOutputURL: stagingCopyURL)
                }
                restoredCount += 1
            } catch {
                // Keep undo record if restore failed
            }
        }

        if restoredCount > 0 && !silent {
            playCompletionFeedback()
            statusMessage = "已恢复原文件"
        }
    }

    private func autoReplaceShelfItemsIfWritable(_ items: [HistoryItem]) async {
        _ = await replaceOriginal(for: items, allowAuthorizationPrompt: false, playFeedback: false)
    }

    private func makeBackupCopy(of sourceURL: URL, itemID: UUID) -> URL? {
        guard let undoRoot = dropShelfUndoDirectory else { return nil }
        let itemDir = undoRoot.appendingPathComponent(itemID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: itemDir)
        do {
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            let backupURL = itemDir.appendingPathComponent(sourceURL.lastPathComponent)
            try FileManager.default.copyItem(at: sourceURL, to: backupURL)
            return backupURL
        } catch {
            try? FileManager.default.removeItem(at: itemDir)
            return nil
        }
    }

    private func clearDropShelfUndoBackup(for itemID: UUID, deleteFolderOnly: URL? = nil) {
        if let record = dropShelfUndoRecords.removeValue(forKey: itemID) {
            try? FileManager.default.removeItem(at: record.backupURL.deletingLastPathComponent())
        } else if let deleteFolderOnly {
            try? FileManager.default.removeItem(at: deleteFolderOnly)
        }
        replacedShelfItemIDs.remove(itemID)
    }

    private func clearAllDropShelfUndoBackups() {
        dropShelfUndoRecords.removeAll()
        replacedShelfItemIDs.removeAll()
        if let undoRoot = dropShelfUndoDirectory {
            try? FileManager.default.removeItem(at: undoRoot)
        }
    }

    private func updateItemOutputReference(itemID: UUID, newOutputURL: URL) {
        let newSize = Self.fileSize(at: newOutputURL)
        if let idx = dropShelfItems.firstIndex(where: { $0.id == itemID }) {
            let old = dropShelfItems[idx]
            dropShelfItems[idx] = old.updatingOutput(
                outputURL: newOutputURL,
                resultBytes: newSize > 0 ? newSize : old.resultBytes
            )
        }
        if let idx = history.firstIndex(where: { $0.id == itemID }) {
            let old = history[idx]
            history[idx] = old.updatingOutput(
                outputURL: newOutputURL,
                resultBytes: newSize > 0 ? newSize : old.resultBytes
            )
            defaults.set(try? PropertyListEncoder().encode(history), forKey: historyKey)
        }
    }

    private func requestDirectoryAuthorization(for directory: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("授权所在文件夹以替换原文件")
        panel.message = L10n.tr("因为输出格式已变更，需要授权所在文件夹才能把原文件移入废纸篓。")
        panel.prompt = L10n.tr("授权并替换")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard url.standardizedFileURL == directory.standardizedFileURL else { return nil }
        return url
    }

    private static func overwriteFileInPlace(target: URL, withContentsOf source: URL) throws {
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: target)
        defer { try? writer.close() }
        try writer.truncate(atOffset: 0)
        while true {
            let chunk = try reader.read(upToCount: 1_048_576)
            guard let chunk, !chunk.isEmpty else { break }
            try writer.write(contentsOf: chunk)
        }
        try writer.synchronize()
    }

    private func appendToDropShelf(_ item: HistoryItem, replacingItemID: UUID? = nil, insertAtIndex: Int? = nil) {
        if let replacingItemID,
           let existingIndex = dropShelfItems.firstIndex(where: { $0.id == replacingItemID }) {
            dropShelfItems[existingIndex] = item
            return
        }
        if let insertAtIndex, insertAtIndex >= 0, insertAtIndex <= dropShelfItems.count {
            dropShelfItems.insert(item, at: insertAtIndex)
            return
        }
        var evictedIDs: [UUID] = []
        if let outputPath = item.outputPath {
            evictedIDs.append(contentsOf: dropShelfItems.filter { $0.outputPath == outputPath && $0.id != item.id }.map(\.id))
            dropShelfItems.removeAll { $0.outputPath == outputPath }
        }
        dropShelfItems.insert(item, at: 0)
        if dropShelfItems.count > 50 {
            evictedIDs.append(contentsOf: dropShelfItems.dropFirst(50).map(\.id))
            dropShelfItems = Array(dropShelfItems.prefix(50))
        }
        for id in evictedIDs {
            dropShelfSourceAccess.removeValue(forKey: id)
            clearDropShelfUndoBackup(for: id)
        }
    }

    private func activateAutomation() {
        isAutomationActive = true
        configureClipboardMonitor()
        if settings.clipboardMonitoringEnabled || settings.clipboardCollectionEnabled { clipboardMonitor.start() }
        restoreFolderWatchers()
    }

    private func updateClipboardMonitorState() {
        guard didStart else { return }
        if settings.clipboardMonitoringEnabled || settings.clipboardCollectionEnabled {
            configureClipboardMonitor()
            clipboardMonitor.start()
        } else {
            clipboardMonitor.stop()
        }
    }

    private func configureClipboardMonitor() {
        clipboardMonitor.onPayload = { [weak self] payload in
            Task { @MainActor in
                guard let self, self.didStart else { return }
                if self.settings.clipboardCollectionEnabled { self.collectClipboardPayload(payload) }
                if self.settings.clipboardMonitoringEnabled { self.enqueueClipboardPayload(payload) }
            }
        }
        clipboardMonitor.onChange = { [weak self] changeCount in
            Task { @MainActor in
                guard let self, let undoAction = self.undoAction, undoAction.changeCount != changeCount,
                      NSPasteboard.general.changeCount == changeCount else { return }
                self.undoAction = nil
                self.undoActionID = nil
                self.canUndoClipboardCompression = false
            }
        }
    }

    private func collectClipboardPayload(_ payload: ClipboardPayload) {
        guard clipboardCollection.append(payload) else { return }
        clipboardCollectionItems = clipboardCollection.items
    }

    private func filePasteboardItems(for urls: [URL]) -> [NSPasteboardItem] {
        urls.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setData(Data([1]), forType: ClipboardMonitor.processedPasteboardType)
            return item
        }
    }

    private func enqueueClipboardPayload(_ payload: ClipboardPayload) {
        guard settings.clipboardMonitoringEnabled else { return }
        undoAction = nil
        undoActionID = nil
        canUndoClipboardCompression = false
        pendingClipboardPayload = payload
        runNextClipboardPayloadIfNeeded()
    }

    private func runNextClipboardPayloadIfNeeded() {
        guard !clipboardTaskRunning, let payload = pendingClipboardPayload else { return }
        pendingClipboardPayload = nil
        clipboardTaskRunning = true
        isProcessing = true
        let generation = clipboardGeneration
        Task {
            defer { finishClipboardTask() }
            guard clipboardWorkIsCurrent(generation, changeCount: payload.changeCount) else { return }
            await processClipboardPayload(payload, generation: generation)
        }
    }

    private func invalidateClipboardWork() {
        clipboardGeneration = UUID()
        pendingClipboardPayload = nil
    }

    func compressClipboardNow(aggressive: Bool) {
        let pasteboard = NSPasteboard.general
        guard let payload = ClipboardMonitor.readPayload(from: pasteboard, changeCount: pasteboard.changeCount) else {
            statusMessage = "剪贴板中没有可压缩的图片或文件"
            return
        }
        let generation = clipboardGeneration
        Task {
            switch payload {
            case .image(let data, let typeIdentifier, let changeCount):
                await processClipboardImage(
                    data: data,
                    typeIdentifier: typeIdentifier,
                    changeCount: changeCount,
                    generation: generation,
                    forceRun: true,
                    aggressive: aggressive
                )
            case .files(let urls, _):
                processDroppedURLs(urls, modifierMode: aggressive ? .aggressive : .standard)
            }
        }
    }

    var canQuickAdjustLatestOutput: Bool {
        if let latestOutputURL {
            let ext = latestOutputURL.pathExtension.lowercased()
            return ImageCompressor.typeIdentifier(forFileExtension: ext) != nil
                || ImageCompressor.detectedTypeIdentifier(at: latestOutputURL) != nil
        }
        if case .image = undoAction {
            return true
        }
        return false
    }

    func downscaleLatestOutput() {
        Task { await quickAdjustLatestImage(scaleFactor: 0.5, jpegQuality: settings.imageQuality) }
    }

    func recompressLatestOutput() {
        Task { await quickAdjustLatestImage(scaleFactor: nil, jpegQuality: 0.62) }
    }

    private func quickAdjustLatestImage(scaleFactor: Double?, jpegQuality: Double) async {
        if let latestFileItem = history.first(where: { $0.kind != .clipboardImage && $0.resolvedOutputURL != nil }),
           canQuickAdjust(latestFileItem) {
            await quickAdjustImageItem(latestFileItem, scaleFactor: scaleFactor, jpegQuality: jpegQuality)
            return
        }

        if case .image(let origData, let origType, _) = undoAction {
            let pasteboard = NSPasteboard.general
            guard let payload = ClipboardMonitor.readPayload(from: pasteboard, changeCount: pasteboard.changeCount),
                  case .image(let data, let typeIdentifier, _) = payload,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else { return }

            let targetMaxDimension: Int? = scaleFactor.map { max(120, Int(max(width, height) * $0)) }
            let options = ImageCompressionOptions(
                resizeRetinaTo1x: false,
                outputWebP: settings.clipboardWebPOutputEnabled,
                outputTypeIdentifier: nil,
                maxPixelDimension: targetMaxDimension,
                jpegQuality: jpegQuality,
                stripMetadata: settings.stripImageMetadata,
                maximumOutputSizeMB: nil,
                pngOptimizationMode: settings.pngOptimizationMode
            )
            if let compressed = try? await Task.detached(priority: .utility, operation: {
                try ImageCompressor.compress(data: data, typeIdentifier: typeIdentifier, options: options)
            }).value {
                let item = NSPasteboardItem()
                item.setData(compressed.data, forType: NSPasteboard.PasteboardType(compressed.typeIdentifier))
                item.setData(Data([1]), forType: ClipboardMonitor.processedPasteboardType)
                pasteboard.clearContents()
                guard pasteboard.writeObjects([item]) else { return }
                undoAction = .image(data: origData, typeIdentifier: origType, changeCount: pasteboard.changeCount)
                if let first = history.first, first.kind == .clipboardImage {
                    history[0] = HistoryItem(
                        id: first.id,
                        name: first.name,
                        kind: first.kind,
                        originalBytes: first.originalBytes,
                        resultBytes: Int64(compressed.data.count)
                    )
                    defaults.set(try? PropertyListEncoder().encode(history), forKey: historyKey)
                }
                showFloatingPillHandler?()
            }
        }
    }

    private func quickAdjustImageItem(_ item: HistoryItem, scaleFactor: Double?, jpegQuality: Double) async {
        await fileProcessingGate.acquire()
        defer { Task { await fileProcessingGate.release() } }

        // When available and not already replaced, prefer reading from original source or current output.
        let sourceAccess = dropShelfSourceAccess[item.id]
        let preferredInputURL: URL
        let fallbackOutputURL = item.resolvedOutputURL
        if let scaleFactor, scaleFactor < 1.0 {
            guard let fallbackOutputURL else { return }
            preferredInputURL = fallbackOutputURL
        } else if let backup = dropShelfUndoRecords[item.id]?.backupURL,
                  FileManager.default.fileExists(atPath: backup.path) {
            preferredInputURL = backup
        } else if !replacedShelfItemIDs.contains(item.id),
                  let orig = sourceAccess?.sourceURL ?? item.resolvedSourceURL {
            preferredInputURL = orig
        } else if let fallbackOutputURL {
            preferredInputURL = fallbackOutputURL
        } else {
            return
        }
        guard let outputURL = fallbackOutputURL else { return }
        let startedOutputFolder = outputFolderURL?.startAccessingSecurityScopedResource() ?? false
        let startedParentScope = sourceAccess?.parentScopeURL?.startAccessingSecurityScopedResource() ?? false
        let startedInputScope = (sourceAccess?.securityScopeURL ?? preferredInputURL).startAccessingSecurityScopedResource()
        let startedOutputFile = outputURL.startAccessingSecurityScopedResource()
        defer {
            if startedOutputFile { outputURL.stopAccessingSecurityScopedResource() }
            if startedInputScope { (sourceAccess?.securityScopeURL ?? preferredInputURL).stopAccessingSecurityScopedResource() }
            if startedParentScope { sourceAccess?.parentScopeURL?.stopAccessingSecurityScopedResource() }
            if startedOutputFolder { outputFolderURL?.stopAccessingSecurityScopedResource() }
        }
        let currentOutputSize = Self.fileSize(at: outputURL)
        guard let data = try? Data(contentsOf: preferredInputURL),
              let inputTypeIdentifier = ImageCompressor.detectedTypeIdentifier(at: preferredInputURL)
                ?? ImageCompressor.typeIdentifier(forFileExtension: preferredInputURL.pathExtension.lowercased()),
              let expectedOutputType = ImageCompressor.detectedTypeIdentifier(at: outputURL)
                ?? ImageCompressor.typeIdentifier(forFileExtension: outputURL.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else { return }

        let targetMaxDimension: Int? = scaleFactor.map { max(120, Int(max(width, height) * $0)) }
        let options = ImageCompressionOptions(
            resizeRetinaTo1x: false,
            outputWebP: false,
            outputTypeIdentifier: expectedOutputType,
            maxPixelDimension: targetMaxDimension,
            jpegQuality: jpegQuality,
            stripMetadata: settings.stripImageMetadata,
            maximumOutputSizeMB: nil,
            pngOptimizationMode: settings.pngOptimizationMode
        )
        guard let compressed = try? await Task.detached(priority: .utility, operation: {
            try ImageCompressor.compress(data: data, typeIdentifier: inputTypeIdentifier, options: options)
        }).value else { return }
        guard compressed.typeIdentifier == expectedOutputType else { return }
        if scaleFactor == nil, currentOutputSize > 0, Int64(compressed.data.count) >= currentOutputSize {
            return
        }

        do {
            let outputParent = outputURL.deletingLastPathComponent()
            if FileManager.default.isWritableFile(atPath: outputParent.path) {
                try compressed.data.write(to: outputURL, options: [.atomic])
            } else {
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(".dropsqueeze-adjust-\(UUID().uuidString).tmp")
                try compressed.data.write(to: tempURL, options: [.atomic])
                defer { try? FileManager.default.removeItem(at: tempURL) }
                try Self.overwriteFileInPlace(target: outputURL, withContentsOf: tempURL)
            }
        } catch {
            return
        }
        registerGeneratedOutput(outputURL)

        let updatedOutputDetails = await MediaTechnicalDetails.read(from: outputURL, kind: item.kind)
        let updatedItem = item.updatingOutput(
            outputURL: outputURL,
            resultBytes: Int64(compressed.data.count),
            outputDetails: updatedOutputDetails ?? item.outputDetails
        )
        if let idx = history.firstIndex(where: { $0.id == item.id || $0.outputPath == item.outputPath }) {
            history[idx] = updatedItem
            defaults.set(try? PropertyListEncoder().encode(history), forKey: historyKey)
        }
        if let shelfIdx = dropShelfItems.firstIndex(where: { $0.id == item.id || $0.outputPath == item.outputPath }) {
            dropShelfItems[shelfIdx] = updatedItem
        }
        CompressionFeedbackController.shared.playFeedback(
            soundName: settings.completionSoundEnabled ? settings.completionSoundName : nil,
            haptics: settings.hapticFeedbackEnabled
        )
        if !isDropZoneCurrentlyPresented {
            showFloatingPillHandler?()
        }
    }

    private func clipboardWorkIsCurrent(_ generation: UUID, changeCount: Int, forceRun: Bool = false) -> Bool {
        if forceRun {
            return generation == clipboardGeneration && NSPasteboard.general.changeCount == changeCount
        }
        return generation == clipboardGeneration && settings.clipboardMonitoringEnabled
            && NSPasteboard.general.changeCount == changeCount
    }

    private func processClipboardPayload(_ payload: ClipboardPayload, generation: UUID) async {
        switch payload {
        case .image(let data, let typeIdentifier, let changeCount):
            await processClipboardImage(data: data, typeIdentifier: typeIdentifier, changeCount: changeCount, generation: generation)
        case .files(let urls, let changeCount):
            await processClipboardFiles(urls: urls, changeCount: changeCount, generation: generation)
        }
    }

    private func processClipboardImage(
        data: Data,
        typeIdentifier: String,
        changeCount: Int,
        generation: UUID,
        forceRun: Bool = false,
        aggressive: Bool = false
    ) async {
        guard let reservation = usageTracker.reserve(.image, isPro: purchaseManager.isPro) else {
            statusMessage = "今日免费图片额度已用完"
            requestPro(for: .imageQuota)
            return
        }
        var succeeded = false
        defer { usageTracker.complete(reservation, succeeded: succeeded) }

        do {
            var options = settings.clipboardImageOptions
            if aggressive {
                options = ImageCompressionOptions(
                    resizeRetinaTo1x: options.resizeRetinaTo1x,
                    outputWebP: options.outputWebP,
                    outputTypeIdentifier: options.outputTypeIdentifier,
                    maxPixelDimension: options.maxPixelDimension ?? 1920,
                    jpegQuality: 0.65,
                    stripMetadata: true,
                    maximumOutputSizeMB: options.maximumOutputSizeMB ?? 2.0,
                    pngOptimizationMode: options.pngOptimizationMode
                )
            }
            guard purchaseManager.isPro || (!options.resizeRetinaTo1x && !options.outputWebP) else { return }
            guard !options.outputWebP || ImageCompressor.webPEncodingAvailable else {
                throw ImageCompressionError.webPUnavailable
            }
            let compressed = try await Task.detached(priority: .utility, operation: {
                try ImageCompressor.compress(data: data, typeIdentifier: typeIdentifier, options: options)
            }).value
            guard clipboardWorkIsCurrent(generation, changeCount: changeCount, forceRun: forceRun) else { return }
            guard let result = compressed else {
                statusMessage = "剪贴板图片已是当前编码下的最小结果"
                return
            }
            let item = NSPasteboardItem()
            item.setData(result.data, forType: NSPasteboard.PasteboardType(result.typeIdentifier))
            item.setData(Data([1]), forType: ClipboardMonitor.processedPasteboardType)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.writeObjects([item]) else {
                let original = NSPasteboardItem()
                original.setData(data, forType: NSPasteboard.PasteboardType(typeIdentifier))
                original.setData(Data([1]), forType: ClipboardMonitor.processedPasteboardType)
                pasteboard.clearContents()
                _ = pasteboard.writeObjects([original])
                statusMessage = "无法更新剪贴板，原图片已保留"
                return
            }
            undoAction = .image(data: data, typeIdentifier: typeIdentifier, changeCount: pasteboard.changeCount)
            let actionID = UUID()
            undoActionID = actionID
            canUndoClipboardCompression = true
            let itemRecord = HistoryItem(
                name: "剪贴板图片",
                kind: .clipboardImage,
                originalBytes: Int64(result.originalByteCount),
                resultBytes: Int64(result.data.count)
            )
            record(itemRecord)
            succeeded = true
            let percent = savingPercent(originalBytes: Int64(result.originalByteCount), resultBytes: Int64(result.data.count))
            setStatus("已省 %d%% · %@ → %@", .integer(percent), .text(formattedSize(Int64(result.originalByteCount))), .text(formattedSize(Int64(result.data.count))))
            sendCompressionNotice(.clipboard(
                fileCount: 1,
                originalBytes: Int64(result.originalByteCount),
                resultBytes: Int64(result.data.count),
                undoID: actionID
            ))
            recognizeLatestText {
                guard let image = NSImage(data: result.data) else { return nil }
                return await VisionTextExtractor.shared.extractText(from: image)
            }
            showFloatingPillHandler?()
        } catch {
            guard clipboardWorkIsCurrent(generation, changeCount: changeCount, forceRun: forceRun) else { return }
            setStatus("剪贴板图片未处理：%@", .error(error))
        }
    }

    private func processClipboardFiles(urls: [URL], changeCount: Int, generation: UUID) async {
        var compressedURLs: [URL] = []
        var outcomes: [FileCompressionOutcome] = []
        for url in urls {
            guard clipboardWorkIsCurrent(generation, changeCount: changeCount) else { return }
            if let outcome = await processFile(url, source: .automatic, reportStatus: false, notifyOnSuccess: false,
                                               shouldStart: { self.clipboardWorkIsCurrent(generation, changeCount: changeCount) }).outcome {
                compressedURLs.append(outcome.outputURL)
                outcomes.append(outcome)
            } else {
                compressedURLs.append(url)
            }
        }

        let pasteboard = NSPasteboard.general
        if !outcomes.isEmpty, clipboardWorkIsCurrent(generation, changeCount: changeCount) {
            pasteboard.clearContents()
            guard pasteboard.writeObjects(filePasteboardItems(for: compressedURLs)) else {
                pasteboard.clearContents()
                _ = pasteboard.writeObjects(filePasteboardItems(for: urls))
                statusMessage = "无法更新剪贴板，原文件仍可用"
                return
            }
            undoAction = .files(urls: urls, changeCount: pasteboard.changeCount)
            let actionID = UUID()
            undoActionID = actionID
            canUndoClipboardCompression = true
            let originalBytes = outcomes.reduce(Int64(0)) { $0 + $1.originalBytes }
            let resultBytes = outcomes.reduce(Int64(0)) { $0 + $1.resultBytes }
            let percent = savingPercent(originalBytes: originalBytes, resultBytes: resultBytes)
            setStatus("已省 %d%% · %@ → %@，可直接粘贴压缩副本", .integer(percent), .text(formattedSize(originalBytes)), .text(formattedSize(resultBytes)))
            sendCompressionNotice(.clipboard(
                fileCount: outcomes.count,
                originalBytes: originalBytes,
                resultBytes: resultBytes,
                undoID: actionID
            ))
        }
    }

    private func finishClipboardTask() {
        clipboardTaskRunning = false
        isProcessing = processingCount > 0
        runNextClipboardPayloadIfNeeded()
    }

    @discardableResult
    private func processFile(
        _ url: URL,
        source: FileSource,
        reportStatus: Bool = true,
        notifyOnSuccess: Bool = true,
        videoPresetOverride: VideoOutputPreset? = nil,
        securityScopeURL: URL? = nil,
        outputNameTemplate: String? = nil,
        profileOverride: SavedCompressionProfile? = nil,
        maximumVideoSizeMBOverride: Int? = nil,
        maximumImageSizeMBOverride: Double? = nil,
        outputDestinationOverride: CompressionOutputDestination? = nil,
        customOutputDirectory: URL? = nil,
        replaceShelfItemID: UUID? = nil,
        preserveShelfOrderIndex: Int? = nil,
        suppressShelfAutoReplace: Bool = false,
        suppressPaywall: Bool = false,
        watchRule: FolderWatchRule? = nil,
        overrideInputURL: URL? = nil,
        shouldStart: () -> Bool = { true },
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async -> FileProcessingResult {
        guard url.isFileURL else { return .rejected }
        let encodingInputURL = overrideInputURL ?? url
        let processingPath = url.standardizedFileURL.path
        guard processingFilePaths.insert(processingPath).inserted else { return .rejected }
        await fileProcessingGate.acquire()
        defer {
            processingFilePaths.remove(processingPath)
            Task { await fileProcessingGate.release() }
        }
        guard !Task.isCancelled, shouldStart() else { return .cancelled }

        let scopedSourceURL = securityScopeURL ?? url
        let startedAccess = scopedSourceURL.startAccessingSecurityScopedResource()
        defer { if startedAccess { scopedSourceURL.stopAccessingSecurityScopedResource() } }
        let sourceRoot = overrideInputURL == nil && scopedSourceURL.standardizedFileURL != url.standardizedFileURL ? securityScopeURL : nil
        guard BatchMediaFileScanner.isRegularInput(encodingInputURL, within: sourceRoot) else {
            if reportStatus { setStatus("暂不支持 %@", .text(url.lastPathComponent)) }
            return .rejected
        }
        if let watchRule {
            guard !isGeneratedOutput(url),
                  watchRule.accepts(url, size: Self.fileSize(at: encodingInputURL)) else { return .rejected }
        }

        let ext = encodingInputURL.pathExtension.lowercased()
        let isSVG = SVGCompressor.isSVG(url: encodingInputURL)
        let detectedImageType = ImageCompressor.detectedTypeIdentifier(at: encodingInputURL)
        let isImage = isSVG || detectedImageType != nil || ImageCompressor.typeIdentifier(forFileExtension: ext) != nil
        let isVideo = ext == "mov" || ext == "mp4" || ext == "m4v"
        let isPDF = ext == "pdf"
        guard isImage || isVideo || isPDF else {
            if reportStatus { setStatus("暂不支持 %@", .text(encodingInputURL.pathExtension.uppercased())) }
            return .rejected
        }
        // Automatic retries must stay quiet; the user already saw the paywall prompt.
        func promptPro(_ reason: PaywallReason) {
            guard !suppressPaywall else { return }
            requestPro(for: reason)
        }
        if isPDF, !purchaseManager.isPro {
            if reportStatus { statusMessage = "PDF 压缩需要 DropSqueeze Pro" }
            promptPro(.pdfCompression)
            return .rejected
        }
        if requiresOutputFolderAuthorization, outputDestinationOverride != .sameAsSource {
            if reportStatus { statusMessage = "压缩结果文件夹无法访问，请重新选择保存位置" }
            return .rejected
        }
        let selectedImageOutputFormat = profileOverride?.imageFileOutputFormat ?? settings.imageFileOutputFormat
        let selectedRetinaDownscale = profileOverride?.retinaDownscaleEnabled ?? settings.retinaDownscaleEnabled
        let selectedGIFConversion = ext == "mov" && (profileOverride?.gifConversionEnabled ?? settings.gifConversionEnabled)
        if isImage, selectedImageOutputFormat == .webP, !purchaseManager.isPro {
            if reportStatus { statusMessage = "文件图片输出 WebP 需要 DropSqueeze Pro" }
            promptPro(.feature(.fileWebPOutput))
            return .rejected
        }
        if isImage, selectedRetinaDownscale, !purchaseManager.isPro {
            if reportStatus { statusMessage = "Retina 缩放配置需要 DropSqueeze Pro" }
            promptPro(.feature(.retinaDownscale))
            return .rejected
        }
        if selectedGIFConversion, !purchaseManager.isPro {
            if reportStatus { statusMessage = "MOV 转 GIF 配置需要 DropSqueeze Pro" }
            promptPro(.feature(.gifConversion))
            return .rejected
        }

        let reservation: UsageReservation?
        if source == .automatic {
            let kind: AutomaticUsageKind = isImage ? .image : .video
            guard let value = usageTracker.reserve(kind, isPro: purchaseManager.isPro) else {
                let reason: PaywallReason = isImage ? .imageQuota : .videoQuota
                statusMessage = isImage ? "今日免费图片额度已用完" : "今日免费视频额度已用完"
                promptPro(reason)
                return .retryable
            }
            reservation = value
        } else {
            reservation = nil
        }
        var succeeded = false
        defer {
            if let reservation { usageTracker.complete(reservation, succeeded: succeeded) }
        }

        let selectedOutputDestination = outputDestinationOverride ?? .appDefault
        let scopedOutputFolder = selectedOutputDestination == .appDefault ? outputFolderURL : nil
        let startedOutputAccess = scopedOutputFolder?.startAccessingSecurityScopedResource() ?? false
        defer { if startedOutputAccess { scopedOutputFolder?.stopAccessingSecurityScopedResource() } }
        var outputDirectory: URL
        if let customOutputDirectory {
            try? FileManager.default.createDirectory(at: customOutputDirectory, withIntermediateDirectories: true)
            outputDirectory = customOutputDirectory
        } else {
            outputDirectory = selectedOutputDestination.resolveDirectory(
                configuredOutputFolder: scopedOutputFolder,
                sourceURL: url
            )
        }
        var isDirectory: ObjCBool = false
        let initialDirWritable = FileManager.default.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && FileManager.default.isWritableFile(atPath: outputDirectory.path)
        let tempRootPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let inputPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let isTempShortcutInput = source == .shortcut && inputPath.hasPrefix(tempRootPath + "/")
        if (!initialDirWritable || isTempShortcutInput),
           (source == .manualDrop || source == .shortcut),
           scopedOutputFolder == nil,
           customOutputDirectory == nil,
           let staging = dropShelfStagingDirectory {
            NSLog("[DropZone] Staging output directory used (%@ -> %@)",
                  outputDirectory.path, staging.path)
            outputDirectory = staging
        }
        isDirectory = false
        guard FileManager.default.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              FileManager.default.isWritableFile(atPath: outputDirectory.path) else {
            if scopedOutputFolder != nil {
                requiresOutputFolderAuthorization = true
            }
            if reportStatus {
                statusMessage = "无法写入压缩结果文件夹，请重新选择一个有写入权限的位置"
                if source == .manualDrop { showDropZoneNotice(statusMessage) }
            }
            NSLog("[DropZone] processFile rejected: outputDirectory not writable (%@)", outputDirectory.path)
            return .rejected
        }
        NSLog("[DropZone] processFile starting file=%@ outputDir=%@", url.lastPathComponent, outputDirectory.path)
        processingCount += 1
        isProcessing = true
        let progressID = UUID()
        activeProgressID = progressID
        activeFileSource = source
        currentFileName = url.lastPathComponent
        let videoShowsProgress = isVideo
        let videoCancellation = isVideo ? VideoTranscoderCancellation() : nil
        activeVideoCancellation = videoCancellation
        currentProgress = videoShowsProgress ? 0 : nil
        defer {
            if activeProgressID == progressID {
                activeProgressID = nil
                currentFileName = nil
                currentProgress = nil
            }
            if activeVideoCancellation === videoCancellation { activeVideoCancellation = nil }
            activeFileSource = nil
            processingCount = max(0, processingCount - 1)
            isProcessing = clipboardTaskRunning || processingCount > 0
        }

        do {
            var outputURL: URL
            let originalSize: Int64
            let resultSize: Int64
            var didConvertImageFormat = false

            if isPDF {
                let compressed = try await Task.detached(priority: .utility) {
                    try PDFCompressor.compressFile(at: encodingInputURL, outputDirectory: outputDirectory)
                }.value
                guard let compressed else {
                    if reportStatus {
                        setStatus("%@：没有更小的结果，原件保留", .text(url.lastPathComponent))
                        if source == .manualDrop { showDropZoneNotice(statusMessage) }
                    }
                    if source == .manualDrop { NSLog("[DropZone] processFile PDF unchanged: %@", url.lastPathComponent) }
                    return .unchanged
                }
                outputURL = compressed.outputURL
                originalSize = compressed.originalByteCount
                resultSize = compressed.resultByteCount
            } else if isSVG {
                let output = try await Task.detached(priority: .utility) { () throws -> (URL, CompressedSVG)? in
                    guard let compressed = try SVGCompressor.compressFile(at: encodingInputURL) else { return nil }
                    return (try SVGCompressor.writeCompressedSVG(compressed, beside: url, in: outputDirectory), compressed)
                }.value
                guard let (writtenURL, compressed) = output else {
                    if reportStatus {
                        setStatus("%@：没有更小的结果，原件保留", .text(url.lastPathComponent))
                        if source == .manualDrop { showDropZoneNotice(statusMessage) }
                    }
                    if source == .manualDrop { NSLog("[DropZone] processFile SVG unchanged: %@", url.lastPathComponent) }
                    return .unchanged
                }
                outputURL = writtenURL
                originalSize = Int64(compressed.originalByteCount)
                resultSize = Int64(compressed.data.count)
                didConvertImageFormat = false
            } else if isImage {
                let options: ImageCompressionOptions
                if let profileOverride {
                    options = ImageCompressionOptions(
                        resizeRetinaTo1x: selectedRetinaDownscale,
                        outputWebP: selectedImageOutputFormat == .webP,
                        outputTypeIdentifier: selectedImageOutputFormat.typeIdentifier,
                        maxPixelDimension: profileOverride.imageResizePreset.maxPixelDimension,
                        jpegQuality: profileOverride.imageQuality,
                        stripMetadata: profileOverride.stripImageMetadata,
                        maximumOutputSizeMB: maximumImageSizeMBOverride ?? profileOverride.imageMaximumSizeMB,
                        pngOptimizationMode: profileOverride.pngOptimizationMode ?? settings.pngOptimizationMode,
                        autoSelectSmallestFormat: selectedImageOutputFormat == .autoSmallest,
                        allowWebPInAutoSmallest: purchaseManager.isPro
                    )
                } else {
                    var currentOptions = settings.fileImageOptions
                    currentOptions = ImageCompressionOptions(
                        resizeRetinaTo1x: currentOptions.resizeRetinaTo1x,
                        outputWebP: currentOptions.outputWebP,
                        outputTypeIdentifier: currentOptions.outputTypeIdentifier,
                        maxPixelDimension: currentOptions.maxPixelDimension,
                        jpegQuality: currentOptions.jpegQuality,
                        stripMetadata: currentOptions.stripMetadata,
                        maximumOutputSizeMB: maximumImageSizeMBOverride ?? currentOptions.maximumOutputSizeMB,
                        pngOptimizationMode: currentOptions.pngOptimizationMode,
                        autoSelectSmallestFormat: currentOptions.autoSelectSmallestFormat,
                        allowWebPInAutoSmallest: purchaseManager.isPro
                    )
                    options = currentOptions
                }
                guard !options.outputWebP || ImageCompressor.webPEncodingAvailable else {
                    throw ImageCompressionError.webPUnavailable
                }
                let output = try await Task.detached(priority: .utility) { () throws -> (URL, CompressedImage)? in
                    guard let compressed = try ImageCompressor.compressFile(at: encodingInputURL, options: options) else { return nil }
                    return (try ImageCompressor.writeCompressedFile(compressed, beside: url, in: outputDirectory), compressed)
                }.value
                guard let (writtenURL, compressed) = output else {
                    if reportStatus {
                        setStatus("%@：没有更小的结果，原件保留", .text(url.lastPathComponent))
                        if source == .manualDrop { showDropZoneNotice(statusMessage) }
                    }
                    if source == .manualDrop { NSLog("[DropZone] processFile Image unchanged: %@", url.lastPathComponent) }
                    return .unchanged
                }
                outputURL = writtenURL
                originalSize = Int64(compressed.originalByteCount)
                resultSize = Int64(compressed.data.count)
                // Compare the real container types: a file whose extension does not match its
                // contents (for example a PNG saved as .jpg) is not a format conversion when the
                // output keeps the detected source format.
                let inputTypeIdentifier = detectedImageType
                    ?? ImageCompressor.typeIdentifier(forFileExtension: ext)
                didConvertImageFormat = inputTypeIdentifier != compressed.typeIdentifier
            } else {
                if selectedGIFConversion {
                    outputURL = try await GIFGenerator.generateSmallerGIF(
                        from: encodingInputURL,
                        outputDirectory: outputDirectory,
                        cancellation: videoCancellation,
                        onProgress: { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeProgressID == progressID else { return }
                                self.currentProgress = progress
                                onProgress?(progress)
                            }
                        }
                    )
                } else {
                    let selectedVideoProfile = profileOverride
                    outputURL = try await VideoTranscoder.transcodeToSmallerMP4(
                        encodingInputURL,
                        preset: videoPresetOverride ?? selectedVideoProfile?.videoOutputPreset ?? settings.videoOutputPreset,
                        codec: selectedVideoProfile?.videoCodecPreference ?? settings.videoCodecPreference,
                        bitrateTarget: selectedVideoProfile?.videoBitrateTarget ?? settings.videoBitrateTarget,
                        maximumFrameRate: selectedVideoProfile?.videoFrameRate ?? settings.videoFrameRate,
                        includesAudio: selectedVideoProfile?.videoIncludesAudio ?? settings.videoIncludesAudio,
                        maximumSizeMB: maximumVideoSizeMBOverride
                            ?? (selectedVideoProfile == nil ? settings.videoMaximumSizeMB : selectedVideoProfile?.videoMaximumSizeMB),
                        outputDirectory: outputDirectory,
                        cancellation: videoCancellation,
                        onProgress: { [weak self] progress in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeProgressID == progressID else { return }
                                self.currentProgress = progress
                                onProgress?(progress)
                            }
                        }
                    )
                }
                originalSize = Self.fileSize(at: encodingInputURL)
                resultSize = Self.fileSize(at: outputURL)
            }

            guard !Task.isCancelled, shouldStart() else {
                let outputStdPath = outputURL.standardizedFileURL.path
                if outputStdPath != url.standardizedFileURL.path,
                   outputStdPath != encodingInputURL.standardizedFileURL.path {
                    try? FileManager.default.removeItem(at: outputURL)
                }
                return .cancelled
            }

            if let outputNameTemplate {
                // The default sidecar is already complete. Keep it if the preferred name cannot be used.
                outputURL = (try? applyOutputNameTemplate(outputNameTemplate, to: outputURL, sourceURL: url)) ?? outputURL
            }

            registerGeneratedOutput(outputURL)
            let historyKind: HistoryItem.Kind = isPDF ? .pdfFile : (isImage ? .imageFile : .videoFile)
            let sourceDetails = await MediaTechnicalDetails.read(from: encodingInputURL, kind: historyKind)
            let outputDetails = await MediaTechnicalDetails.read(
                from: outputURL,
                kind: selectedGIFConversion ? .imageFile : historyKind
            )

            let itemID = replaceShelfItemID ?? UUID()
            let recordedItem = HistoryItem(
                id: itemID,
                name: url.lastPathComponent,
                kind: historyKind,
                originalBytes: originalSize,
                resultBytes: resultSize,
                sourceURL: url,
                outputURL: outputURL,
                sourceDetails: sourceDetails,
                outputDetails: outputDetails
            )
            record(recordedItem, replacingID: replaceShelfItemID)
            if source == .manualDrop {
                dropShelfSourceAccess[itemID] = DropShelfSourceAccess(
                    sourceURL: url,
                    securityScopeURL: scopedSourceURL
                )
                appendToDropShelf(
                    recordedItem,
                    replacingItemID: replaceShelfItemID,
                    insertAtIndex: preserveShelfOrderIndex
                )
                if settings.replaceOriginalByDefault && !suppressShelfAutoReplace {
                    await autoReplaceShelfItemsIfWritable([recordedItem])
                }
            }
            succeeded = true
            if reportStatus {
                if didConvertImageFormat {
                    setStatus("图片格式已转换：%@", .text(outputURL.lastPathComponent))
                } else {
                    let percent = savingPercent(originalBytes: originalSize, resultBytes: resultSize)
                    let mediaLabel = isPDF ? "PDF" : (isImage ? "图片" : "视频")
                    setStatus("%@已省 %d%%：%@", .localized(mediaLabel), .integer(percent), .text(outputURL.lastPathComponent))
                }
            }
            let outcome = FileCompressionOutcome(
                outputURL: outputURL,
                originalBytes: originalSize,
                resultBytes: resultSize,
                didConvertFormat: didConvertImageFormat
            )
            if notifyOnSuccess { notifyFileCompression([outcome]) }
            if isImage && !isSVG {
                let target = outputURL
                let accessURL = scopedOutputFolder ?? scopedSourceURL
                recognizeLatestText {
                    let started = accessURL.startAccessingSecurityScopedResource()
                    defer { if started { accessURL.stopAccessingSecurityScopedResource() } }
                    return await VisionTextExtractor.shared.extractText(from: target)
                }
            } else {
                clearRecognizedText()
            }
            if !(source == .manualDrop && isDropZoneCurrentlyPresented) {
                showFloatingPillHandler?()
            }
            if source == .manualDrop {
                NSLog("[DropZone] processFile compressed: %@ (%lld -> %lld bytes) out=%@",
                      url.lastPathComponent, originalSize, resultSize, outputURL.path)
                pruneCaches()
            }
            return .compressed(outcome)
        } catch {
            switch error {
            case VideoTranscodingError.cancelled, GIFGenerationError.cancelled:
                if reportStatus { setStatus("已取消：%@", .text(url.lastPathComponent)) }
                return .cancelled
            default:
                break
            }
            if reportStatus {
                setStatus("%@：%@", .text(url.lastPathComponent), .error(error))
                if source == .manualDrop { showDropZoneNotice(statusMessage) }
            }
            if source == .manualDrop {
                NSLog("[DropZone] processFile error for %@: %@", url.lastPathComponent, error.localizedDescription)
            }
            return Self.isTransientFailure(error) ? .retryable : .rejected
        }
    }

    private func record(_ item: HistoryItem, replacingID: UUID? = nil) {
        if let replacingID {
            if let existingIdx = history.firstIndex(where: { $0.id == replacingID }) {
                let previousSaved = history[existingIdx].savedBytes
                history[existingIdx] = item
                defaults.set(try? PropertyListEncoder().encode(history), forKey: historyKey)
                let deltaSaved = item.savedBytes - previousSaved
                if deltaSaved != 0 {
                    defaults.set(max(0, totalSavedBytes + deltaSaved), forKey: totalSavedKey)
                    if deltaSaved > 0 { usageTracker.recordSavedBytes(deltaSaved) }
                }
                return
            }
            if let shelfIdx = dropShelfItems.firstIndex(where: { $0.id == replacingID }) {
                let previousSaved = dropShelfItems[shelfIdx].savedBytes
                let deltaSaved = item.savedBytes - previousSaved
                if deltaSaved != 0 {
                    defaults.set(max(0, totalSavedBytes + deltaSaved), forKey: totalSavedKey)
                    if deltaSaved > 0 { usageTracker.recordSavedBytes(deltaSaved) }
                }
            }
            return
        }
        history.insert(item, at: 0)
        history = Array(history.prefix(10))
        defaults.set(try? PropertyListEncoder().encode(history), forKey: historyKey)
        defaults.set(totalSavedBytes + item.savedBytes, forKey: totalSavedKey)
        defaults.set(totalCompressionCount + 1, forKey: totalCountKey)
        usageTracker.recordSavedBytes(item.savedBytes)
        if let date = defaults.object(forKey: dailyCountDateKey) as? Date,
           Calendar.current.isDateInToday(date) {
            defaults.set(defaults.integer(forKey: dailyCountKey) + 1, forKey: dailyCountKey)
        } else {
            defaults.set(Date(), forKey: dailyCountDateKey)
            defaults.set(1, forKey: dailyCountKey)
        }
    }

    private func notifyFileCompression(_ outcomes: [FileCompressionOutcome]) {
        guard !outcomes.isEmpty else { return }
        let originalBytes = outcomes.reduce(Int64(0)) { $0 + $1.originalBytes }
        let resultBytes = outcomes.reduce(Int64(0)) { $0 + $1.resultBytes }
        sendCompressionNotice(.files(
            fileCount: outcomes.count,
            originalBytes: originalBytes,
            resultBytes: resultBytes,
            includesFormatConversion: outcomes.contains(where: \.didConvertFormat)
        ))
    }

    private func sendCompressionNotice(_ notice: CompressionNotice) {
        playCompletionFeedback()
        let savedBytes: Int64
        switch notice {
        case .clipboard(_, let originalBytes, let resultBytes, _),
             .files(_, let originalBytes, let resultBytes, _):
            savedBytes = max(0, originalBytes - resultBytes)
        }
        reviewPromptTracker.recordCompressionAhaMoment(
            savedBytes: savedBytes,
            isPaywallPresented: self.paywallRequest != nil
        )
        guard settings.notificationsEnabled else { return }
        compressionNotificationHandler?(notice)
    }

    func playCompletionFeedback() {
        CompressionFeedbackController.shared.playFeedback(
            soundName: settings.completionSoundEnabled ? settings.completionSoundName : nil,
            haptics: settings.hapticFeedbackEnabled
        )
    }

    private func savingPercent(originalBytes: Int64, resultBytes: Int64) -> Int {
        guard originalBytes > 0, resultBytes < originalBytes else { return 0 }
        return Int((Double(originalBytes - resultBytes) / Double(originalBytes)) * 100)
    }

    private func restoreFolderWatchers() {
        stopAllFolderWatchers()
        guard settings.folderMonitoringEnabled else { return }
        var didRefreshBookmarks = false
        for folder in folderBookmarks {
            if !purchaseManager.isPro, !directoryWatchers.isEmpty { break }
            guard let (url, refreshedData) = Self.resolveBookmark(folder.bookmarkData) else {
                setStatus("监控文件夹授权已失效：%@", .text(folder.path))
                continue
            }
            if refreshedData != folder.bookmarkData,
               let index = folderBookmarks.firstIndex(where: { $0.id == folder.id }) {
                folderBookmarks[index].bookmarkData = refreshedData
                didRefreshBookmarks = true
            }
            installFolderWatcher(for: folder, url: url)
        }
        if didRefreshBookmarks { persistFolderBookmarks() }
        if isWatchingFolder, !purchaseManager.isPro, folderBookmarks.count > 1 {
            statusMessage = "免费版正在监控第一个文件夹；升级 Pro 可同时监控多个"
        }
    }

    private func installFolderWatcher(for folder: FolderBookmark, url: URL) {
        guard directoryWatchers[folder.id] == nil else { return }
        let startedAccess = url.startAccessingSecurityScopedResource()
        guard startedAccess else {
            setStatus("无法持续访问此文件夹，请重新选择：%@", .text(url.lastPathComponent))
            return
        }

        let watcher = DirectoryWatcher(directoryURL: url, rule: folder.rule) { [weak self] events in
            guard let self else { return [] }
            return await self.processWatchedFiles(events, folder: folder, directory: url)
        }
        guard watcher.start() else {
            url.stopAccessingSecurityScopedResource()
            setStatus("无法监控此文件夹，请重新授权：%@", .text(url.lastPathComponent))
            return
        }
        directoryWatchers[folder.id] = watcher
        scopedFolderURLs[folder.id] = url
        setStatus("正在监控：%@", .text(url.lastPathComponent))
    }

    /// Compresses files reported by a folder watcher and answers which ones deserve another try.
    private func processWatchedFiles(
        _ events: [DirectoryWatcherEvent],
        folder: FolderBookmark,
        directory: URL
    ) async -> Set<URL> {
        guard settings.folderMonitoringEnabled, !events.isEmpty else { return [] }
        let profile = folder.rule.resolvedCompressionProfile(savedProfiles: settings.savedProfiles)
        if !folder.rule.usesCurrentCompressionProfile, profile == nil {
            setStatus("监控文件夹配置已删除，请为 %@ 选择其他配置", .text(directory.lastPathComponent))
            return []
        }

        var retryURLs: Set<URL> = []
        for event in events {
            guard !Task.isCancelled, settings.folderMonitoringEnabled, directoryWatchers[folder.id] != nil else { break }
            let result = await processFile(
                event.url,
                source: .automatic,
                securityScopeURL: directory,
                outputNameTemplate: folder.rule.outputNameTemplate,
                profileOverride: profile,
                suppressPaywall: event.retryAttempt > 0,
                watchRule: folder.rule
            )
            if case .retryable = result { retryURLs.insert(event.url) }
        }
        return retryURLs
    }

    private func stopFolderWatcher(id: UUID) {
        directoryWatchers.removeValue(forKey: id)?.stop()
        scopedFolderURLs.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
    }

    private func stopAllFolderWatchers() {
        for id in Array(directoryWatchers.keys) { stopFolderWatcher(id: id) }
    }

    private func persistFolderBookmarks() {
        if let data = try? PropertyListEncoder().encode(folderBookmarks) {
            defaults.set(data, forKey: folderBookmarksKey)
        }
        monitoredFolders = folderBookmarks.map { MonitoredFolder(id: $0.id, path: $0.path, rule: $0.rule) }
    }

    // MARK: - Generated outputs

    private func isGeneratedOutput(_ url: URL) -> Bool {
        guard let recordedAt = generatedOutputPaths[url.standardizedFileURL.path],
              Date().timeIntervalSince(recordedAt) < Self.generatedOutputRetention,
              let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
              let modifiedAt = values.contentModificationDate else { return false }
        return modifiedAt <= recordedAt && (values.creationDate ?? modifiedAt) <= recordedAt
    }

    func registerGeneratedOutput(_ url: URL) {
        generatedOutputPaths[url.standardizedFileURL.path] = Date()
        let cutoff = Date().addingTimeInterval(-Self.generatedOutputRetention)
        generatedOutputPaths = generatedOutputPaths.filter { $0.value >= cutoff }
        if generatedOutputPaths.count > Self.generatedOutputLimit {
            let recent = generatedOutputPaths.sorted { $0.value > $1.value }.prefix(Self.generatedOutputLimit)
            generatedOutputPaths = Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value) })
        }
        defaults.set(try? PropertyListEncoder().encode(generatedOutputPaths), forKey: generatedOutputPathsKey)
    }

    /// Failures worth retrying are the ones that can clear up on their own: a screenshot that is
    /// still being written, a temporarily unavailable volume, or a full disk.
    private static func isTransientFailure(_ error: Error) -> Bool {
        if let cocoaError = error as? CocoaError {
            switch cocoaError.code {
            case .fileReadNoSuchFile, .fileReadUnknown, .fileReadNoPermission, .fileReadCorruptFile,
                 .fileLocking, .fileWriteUnknown, .fileWriteNoPermission, .fileWriteOutOfSpace,
                 .fileWriteVolumeReadOnly:
                return true
            default:
                return false
            }
        }
        return error is POSIXError
    }

    func applyOutputNameTemplate(_ template: String, to outputURL: URL, sourceURL: URL) throws -> URL {
        let inputStem = sourceURL.deletingPathExtension().lastPathComponent
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyyMMdd-HHmmss"
        var stem = template
            .replacingOccurrences(of: "{date}", with: date.string(from: Date()))
            .replacingOccurrences(of: "{name}", with: inputStem)
        stem = String(stem.filter { $0 != "/" && $0 != ":" && $0 != "\0" }.prefix(120))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if stem.isEmpty || stem == "." || stem == ".." { stem = "compressed" }
        let ext = outputURL.pathExtension
        let directory = outputURL.deletingLastPathComponent()
        // In the same folder, a name identical to the source looks like a brand new file to the
        // folder watcher, so the copy always keeps a suffix.
        let needsTag = directory.standardizedFileURL == sourceURL.deletingLastPathComponent().standardizedFileURL
            && stem.caseInsensitiveCompare(inputStem) == .orderedSame
        return try SidecarOutput.publish(outputURL, stem: stem, tag: needsTag ? "-compressed" : "", extension: ext)
    }

    private func handleEntitlementChange(isPro: Bool) {
        if isPro {
            statusMessage = "DropSqueeze Pro 已解锁"
        } else {
            settings.disableProFeatures()
            statusMessage = "Pro 权限已结束，高阶规则已关闭"
        }
        if isAutomationActive { restoreFolderWatchers() }
    }

    private static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func resolveBookmark(_ data: Data) -> (URL, Data)? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        guard !HistoryItem.isTrashedURL(url) else { return nil }
        guard isStale else { return (url, data) }

        let startedAccess = url.startAccessingSecurityScopedResource()
        defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
        guard let refreshedData = try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return nil }
        return (url, refreshedData)
    }
}
