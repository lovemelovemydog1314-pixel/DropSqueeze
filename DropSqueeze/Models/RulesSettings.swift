import Combine
import Foundation
import UniformTypeIdentifiers

enum ProFeature: String, CaseIterable, Identifiable, Sendable, Equatable {
    case retinaDownscale
    case clipboardWebPOutput
    case fileWebPOutput
    case gifConversion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .retinaDownscale: return "Retina 截图缩至 1×"
        case .clipboardWebPOutput: return "剪贴板图片转为 WebP"
        case .fileWebPOutput: return "文件输出转为 WebP"
        case .gifConversion: return "录屏自动转为 GIF"
        }
    }

    var detail: String {
        switch self {
        case .retinaDownscale: return "根据图片 DPI 元数据识别 2× 截图并缩小到标准尺寸。"
        case .clipboardWebPOutput: return "剪贴板图片以 WebP 替换；部分应用可能不接受 WebP 剪贴板内容。"
        case .fileWebPOutput: return "静态图片文件另存为 WebP；动画 GIF 保留动画并继续输出为 GIF。"
        case .gifConversion: return "将不超过 15 秒的 MOV 录屏转为最高 30 帧/秒的 GIF。"
        }
    }
}

enum FolderWatchScope: String, CaseIterable, Codable, Identifiable, Equatable {
    case screenshotsAndRecordings
    case images
    case videos
    case allSupported

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenshotsAndRecordings: return "截图和录屏"
        case .images: return "所有图片"
        case .videos: return "所有视频"
        case .allSupported: return "图片、视频和 PDF"
        }
    }
}

/// Recognises file names that a folder rule produced itself, so watching a folder cannot feed on
/// its own output — even after a restart, when the in-memory list of generated files is gone.
struct WatchOutputNamePattern: Equatable {
    private enum Token: Equatable {
        case literal(String)
        case sourceName
        case timestamp
    }

    private let tokens: [Token]
    private let isUsable: Bool

    init(template: String) {
        let sanitized = String(template.filter { $0 != "/" && $0 != ":" && $0 != "\0" })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var tokens: [Token] = []
        var literal = ""
        var rest = Substring(sanitized)

        while !rest.isEmpty {
            if rest.hasPrefix("{name}") {
                if !literal.isEmpty {
                    tokens.append(.literal(literal))
                    literal = ""
                }
                tokens.append(.sourceName)
                rest = rest.dropFirst("{name}".count)
            } else if rest.hasPrefix("{date}") {
                if !literal.isEmpty {
                    tokens.append(.literal(literal))
                    literal = ""
                }
                tokens.append(.timestamp)
                rest = rest.dropFirst("{date}".count)
            } else {
                literal.append(rest.removeFirst())
            }
        }
        if !literal.isEmpty { tokens.append(.literal(literal)) }

        self.tokens = tokens
        // `{name}` on its own renders the original name, so treating it as "generated" would skip
        // every file in the folder. Only templates that add something are used for filtering.
        self.isUsable = tokens.contains { token in
            switch token {
            case .literal(let value): return !value.isEmpty
            case .timestamp: return true
            case .sourceName: return false
            }
        }
    }

    func matches(_ stem: String) -> Bool {
        guard isUsable else { return false }
        if matchesExactly(Array(stem)) { return true }
        // Name collisions append `-2`, `-3`, ... to the generated file.
        guard let dash = stem.lastIndex(of: "-") else { return false }
        let collisionSuffix = stem[stem.index(after: dash)...]
        guard let index = Int(collisionSuffix), index >= 2,
              String(index) == collisionSuffix else { return false }
        return matchesExactly(Array(stem[..<dash]))
    }

    private func matchesExactly(_ characters: [Character]) -> Bool {
        guard !characters.isEmpty else { return false }
        // Each entry indicates whether the remaining tokens match from that offset.
        // Reuse suffix results so repeated {name} tokens never trigger backtracking.
        let length = characters.count
        var suffix = Array(repeating: false, count: length + 1)
        suffix[length] = true
        for token in tokens.reversed() {
            var matches = Array(repeating: false, count: length + 1)
            switch token {
            case .literal(let value):
                let literal = Array(value)
                if literal.count <= length {
                    for index in 0...(length - literal.count) where suffix[index + literal.count] {
                        matches[index] = characters[index...].starts(with: literal)
                    }
                }
            case .timestamp:
                // {date} renders as yyyyMMdd-HHmmss.
                if length >= 15 {
                    for index in 0...(length - 15) where suffix[index + 15] && characters[index + 8] == "-" {
                        matches[index] = characters[index..<(index + 8)].allSatisfy(\.isNumber)
                            && characters[(index + 9)..<(index + 15)].allSatisfy(\.isNumber)
                    }
                }
            case .sourceName:
                var canMatchAfterName = false
                for index in (0..<length).reversed() {
                    canMatchAfterName = canMatchAfterName || suffix[index + 1]
                    matches[index] = canMatchAfterName
                }
            }
            suffix = matches
        }
        return suffix[0]
    }
}

struct FolderWatchRule: Codable, Equatable {
    var scope: FolderWatchScope = .screenshotsAndRecordings
    var includeSubfolders = false
    var filenameContains = ""
    var maximumFileSizeMB: Int?
    var outputNameTemplate = "{name}-compressed"
    var compressionProfileIdentifier = CompressionProfileReference.currentIdentifier

    private enum CodingKeys: String, CodingKey {
        case scope
        case includeSubfolders
        case filenameContains
        case maximumFileSizeMB
        case outputNameTemplate
        case compressionProfileIdentifier
    }

    init(
        scope: FolderWatchScope = .screenshotsAndRecordings,
        includeSubfolders: Bool = false,
        filenameContains: String = "",
        maximumFileSizeMB: Int? = nil,
        outputNameTemplate: String = "{name}-compressed",
        compressionProfileIdentifier: String = CompressionProfileReference.currentIdentifier
    ) {
        self.scope = scope
        self.includeSubfolders = includeSubfolders
        self.filenameContains = filenameContains
        self.maximumFileSizeMB = maximumFileSizeMB
        self.outputNameTemplate = outputNameTemplate
        self.compressionProfileIdentifier = compressionProfileIdentifier
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scope = try container.decodeIfPresent(FolderWatchScope.self, forKey: .scope) ?? .screenshotsAndRecordings
        includeSubfolders = try container.decodeIfPresent(Bool.self, forKey: .includeSubfolders) ?? false
        filenameContains = try container.decodeIfPresent(String.self, forKey: .filenameContains) ?? ""
        maximumFileSizeMB = try container.decodeIfPresent(Int.self, forKey: .maximumFileSizeMB)
        outputNameTemplate = try container.decodeIfPresent(String.self, forKey: .outputNameTemplate) ?? "{name}-compressed"
        compressionProfileIdentifier = try container.decodeIfPresent(String.self, forKey: .compressionProfileIdentifier)
            ?? CompressionProfileReference.currentIdentifier
    }

    func resolvedCompressionProfile(savedProfiles: [SavedCompressionProfile]) -> SavedCompressionProfile? {
        CompressionProfileReference.resolve(compressionProfileIdentifier, savedProfiles: savedProfiles)
    }

    var usesCurrentCompressionProfile: Bool {
        CompressionProfileReference.isCurrent(compressionProfileIdentifier)
    }

    var outputNamePattern: WatchOutputNamePattern {
        WatchOutputNamePattern(template: outputNameTemplate)
    }

    func accepts(_ url: URL, size: Int64) -> Bool {
        let ext = url.pathExtension.lowercased()
        let isSVG = ext == "svg"
        let isVideo = ["mov", "mp4", "m4v"].contains(ext)
        let isPDF = ext == "pdf"
        let stem = url.deletingPathExtension().lastPathComponent
        let lowerStem = stem.lowercased()
        guard !lowerStem.hasSuffix("-compressed"), !lowerStem.contains("-compressed-") else { return false }
        // Files named the way this rule names its output are the rule's own results.
        guard !outputNamePattern.matches(stem) else { return false }
        if !filenameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !lowerStem.localizedCaseInsensitiveContains(filenameContains.trimmingCharacters(in: .whitespacesAndNewlines)) { return false }
        if let maximumFileSizeMB, maximumFileSizeMB > 0,
           Double(size) > Double(maximumFileSizeMB) * 1_000_000 { return false }
        func isImage() -> Bool {
            isSVG || ImageCompressor.typeIdentifier(forFileExtension: ext) != nil
                || (!isVideo && !isPDF && ImageCompressor.detectedTypeIdentifier(at: url) != nil)
        }
        switch scope {
        case .screenshotsAndRecordings:
            let screenshot = ["screen shot", "screenshot", "截屏", "屏幕快照", "屏幕截图", "屏幕截屏",
                              "截圖", "螢幕快照", "螢幕截圖", "螢幕截屏", "スクリーンショット"]
                .contains(where: lowerStem.contains)
            let recording = ["screen recording", "屏幕录制", "录屏", "螢幕錄製", "螢幕錄影", "螢幕錄屏",
                             "画面収録", "スクリーン収録"]
                .contains(where: lowerStem.contains)
            return (screenshot && isImage()) || (recording && ext == "mov")
        case .images: return isImage()
        case .videos: return isVideo
        case .allSupported: return isVideo || isPDF || isImage()
        }
    }
}

struct AutomationWorkflowRecipe: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var rule: FolderWatchRule
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, rule: FolderWatchRule, updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.rule = rule
        self.updatedAt = updatedAt
    }

    func isAvailable(savedProfiles: [SavedCompressionProfile]) -> Bool {
        rule.usesCurrentCompressionProfile
            || rule.resolvedCompressionProfile(savedProfiles: savedProfiles) != nil
    }

    @MainActor func summary(savedProfiles: [SavedCompressionProfile]) -> String {
        let profileName: String
        if rule.usesCurrentCompressionProfile {
            profileName = L10n.tr("当前设置")
        } else {
            profileName = rule.resolvedCompressionProfile(savedProfiles: savedProfiles)?.name ?? L10n.tr("配置已删除")
        }
        var details = [L10n.tr(rule.scope.title), profileName]
        if rule.includeSubfolders { details.append(L10n.tr("含子文件夹")) }
        if !rule.filenameContains.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            details.append(L10n.tr("文件名包含「%@」", rule.filenameContains))
        }
        if let maximumFileSizeMB = rule.maximumFileSizeMB, maximumFileSizeMB > 0 {
            details.append("≤ \(maximumFileSizeMB) MB")
        }
        return details.joined(separator: " · ")
    }
}

struct FolderBookmark: Codable, Identifiable {
    let id: UUID
    let path: String
    var bookmarkData: Data
    var rule: FolderWatchRule

    init(id: UUID = UUID(), path: String, bookmarkData: Data, rule: FolderWatchRule = FolderWatchRule()) {
        self.id = id
        self.path = path
        self.bookmarkData = bookmarkData
        self.rule = rule
    }

    private enum CodingKeys: String, CodingKey { case id, path, bookmarkData, rule }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        path = try container.decode(String.self, forKey: .path)
        bookmarkData = try container.decode(Data.self, forKey: .bookmarkData)
        rule = try container.decodeIfPresent(FolderWatchRule.self, forKey: .rule) ?? FolderWatchRule()
    }
}

struct MonitoredFolder: Identifiable, Equatable {
    let id: UUID
    let path: String
    var rule: FolderWatchRule = FolderWatchRule()

    var displayName: String { URL(fileURLWithPath: path).lastPathComponent }
}

enum PaywallReason: Equatable {
    case general
    case imageQuota
    case videoQuota
    case pdfCompression
    case secondFolder
    case batchCompression
    case feature(ProFeature)

    var title: String {
        switch self {
        case .general: return "解锁 DropSqueeze Pro"
        case .imageQuota: return "今日免费图片额度已用完"
        case .videoQuota: return "今日免费视频额度已用完"
        case .pdfCompression: return "解锁 PDF 压缩"
        case .secondFolder: return "添加第二个监控文件夹"
        case .batchCompression: return "批量压缩属于 Pro 功能"
        case .feature(let feature): return "解锁：\(feature.title)"
        }
    }

    @MainActor var localizedTitle: String {
        if case .feature(let feature) = self {
            return L10n.tr("解锁：%@", L10n.tr(feature.title))
        }
        return L10n.tr(title)
    }

    var detail: String {
        switch self {
        case .general: return "解锁无限自动压缩、批量处理、多文件夹监控，以及 WebP、Retina、GIF 和 PDF 压缩。"
        case .imageQuota: return "Pro 可无限自动压缩剪贴板与文件夹中的图片。"
        case .videoQuota: return "Pro 可无限自动转码录屏，并启用高阶视频规则。"
        case .pdfCompression: return "Pro 可优化 PDF 中的图像并生成保留原件的压缩副本；加密或数字签名文件会跳过。"
        case .secondFolder: return "免费版可监控一个文件夹；Pro 可监控多个文件夹。"
        case .batchCompression: return "免费版可拖入单个文件；Pro 可一次处理多个文件。"
        case .feature(let feature): return feature.detail
        }
    }
}

struct PaywallRequest: Identifiable {
    let id = UUID()
    let reason: PaywallReason
    let weeklySavedBytes: Int64
}

enum ImageResizePreset: String, CaseIterable, Identifiable, Codable, Sendable, Equatable {
    case original
    case max4096
    case max2560
    case max1920

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "保留原尺寸"
        case .max4096: return "最长边 4096 像素"
        case .max2560: return "最长边 2560 像素"
        case .max1920: return "最长边 1920 像素"
        }
    }

    var maxPixelDimension: Int? {
        switch self {
        case .original: return nil
        case .max4096: return 4096
        case .max2560: return 2560
        case .max1920: return 1920
        }
    }
}

enum PNGOptimizationMode: String, CaseIterable, Identifiable, Codable, Sendable, Equatable {
    case smartLossy
    case lossless

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartLossy: return "智能压缩（推荐）"
        case .lossless: return "无损优化"
        }
    }
}

enum ImageFileOutputFormat: String, CaseIterable, Identifiable, Codable, Sendable, Equatable {
    case original
    case autoSmallest
    case jpeg
    case heic
    case png
    case webP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "保持原格式"
        case .autoSmallest: return "自动选最小"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .png: return "PNG"
        case .webP: return "WebP · Pro"
        }
    }

    var typeIdentifier: String? {
        switch self {
        case .original, .autoSmallest: return nil
        case .jpeg: return UTType.jpeg.identifier
        case .heic: return UTType.heic.identifier
        case .png: return UTType.png.identifier
        case .webP: return UTType.webP.identifier
        }
    }
}

struct ImageCompressionOptions: Sendable {
    let resizeRetinaTo1x: Bool
    let outputWebP: Bool
    let outputTypeIdentifier: String?
    let maxPixelDimension: Int?
    let jpegQuality: Double
    let stripMetadata: Bool
    let maximumOutputSizeMB: Double?
    let pngOptimizationMode: PNGOptimizationMode
    let autoSelectSmallestFormat: Bool
    let allowWebPInAutoSmallest: Bool

    init(
        resizeRetinaTo1x: Bool,
        outputWebP: Bool,
        outputTypeIdentifier: String?,
        maxPixelDimension: Int?,
        jpegQuality: Double,
        stripMetadata: Bool,
        maximumOutputSizeMB: Double?,
        pngOptimizationMode: PNGOptimizationMode = .smartLossy,
        autoSelectSmallestFormat: Bool = false,
        allowWebPInAutoSmallest: Bool = false
    ) {
        self.resizeRetinaTo1x = resizeRetinaTo1x
        self.outputWebP = outputWebP
        self.outputTypeIdentifier = outputTypeIdentifier
        self.maxPixelDimension = maxPixelDimension
        self.jpegQuality = jpegQuality
        self.stripMetadata = stripMetadata
        self.maximumOutputSizeMB = maximumOutputSizeMB
        self.pngOptimizationMode = pngOptimizationMode
        self.autoSelectSmallestFormat = autoSelectSmallestFormat
        self.allowWebPInAutoSmallest = allowWebPInAutoSmallest
    }

    static let standard = ImageCompressionOptions(
        resizeRetinaTo1x: false,
        outputWebP: false,
        outputTypeIdentifier: nil,
        maxPixelDimension: nil,
        jpegQuality: 0.88,
        stripMetadata: false,
        maximumOutputSizeMB: nil,
        pngOptimizationMode: .smartLossy,
        autoSelectSmallestFormat: false,
        allowWebPInAutoSmallest: false
    )
}

enum ImageOutputSizeLimit {
    static let minimumMegabytes = 0.1
    static let maximumMegabytes = 5_000.0

    static func bytes(for megabytes: Double?) -> Int64? {
        guard let megabytes,
              megabytes.isFinite,
              (minimumMegabytes...maximumMegabytes).contains(megabytes) else { return nil }
        return Int64((megabytes * 1_000_000).rounded(.down))
    }
}

enum CompressionScenario: String, CaseIterable, Codable, Identifiable, Sendable {
    case balanced
    case messaging
    case weChat
    case highQuality
    case emailAttachment
    case webPublishing
    case silentTutorial
    case archive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .balanced: return "均衡"
        case .messaging: return "聊天分享"
        case .weChat: return "微信直发"
        case .highQuality: return "高画质"
        case .emailAttachment: return "邮件附件"
        case .webPublishing: return "网页图片"
        case .silentTutorial: return "教程录屏 · 静音"
        case .archive: return "清晰归档"
        }
    }

    var detail: String {
        switch self {
        case .balanced: return "日常图片与 720p 视频"
        case .messaging: return "缩小图片并优先控制视频体积"
        case .weChat: return "视频控制在 ≤25 MB 微信上限以内；图片 1080p JPEG"
        case .highQuality: return "保留高分辨率与图像细节"
        case .emailAttachment: return "图片清除位置等信息；视频优先控制在 10 MB 内"
        case .webPublishing: return "图片输出 WebP 并移除多余元数据"
        case .silentTutorial: return "剥离麦克风杂音与系统音轨；720p 30fps，体积大幅精简"
        case .archive: return "保留原始图像信息并优先保存细节"
        }
    }

    var requiredProFeature: ProFeature? {
        self == .webPublishing ? .fileWebPOutput : nil
    }

    var profile: SavedCompressionProfile {
        let imageResizePreset: ImageResizePreset
        let imageQuality: Double
        let imageFileOutputFormat: ImageFileOutputFormat
        let stripImageMetadata: Bool
        let videoOutputPreset: VideoOutputPreset
        let videoCodecPreference: VideoCodecPreference
        let videoBitrateTarget: VideoBitrateTarget
        let videoFrameRate: VideoFrameRate
        var videoIncludesAudio = true
        var videoMaximumSizeMB: Int? = nil
        var imageMaximumSizeMB: Double? = nil
        let pngOptimizationMode: PNGOptimizationMode

        switch self {
        case .balanced:
            imageResizePreset = .max2560
            imageQuality = 0.84
            imageFileOutputFormat = .original
            stripImageMetadata = false
            pngOptimizationMode = .smartLossy
            videoOutputPreset = .standard720p
            videoCodecPreference = .automatic
            videoBitrateTarget = .balanced
            videoFrameRate = .original
        case .messaging:
            imageResizePreset = .max1920
            imageQuality = 0.76
            imageFileOutputFormat = .jpeg
            stripImageMetadata = true
            pngOptimizationMode = .smartLossy
            videoOutputPreset = .compact10MB
            videoCodecPreference = .hevc
            videoBitrateTarget = .economy
            videoFrameRate = .fps30
            imageMaximumSizeMB = 5
        case .weChat:
            imageResizePreset = .max1920
            imageQuality = 0.80
            imageFileOutputFormat = .jpeg
            stripImageMetadata = true
            pngOptimizationMode = .smartLossy
            videoOutputPreset = .share25MB
            videoCodecPreference = .h264
            videoBitrateTarget = .economy
            videoFrameRate = .fps30
            videoIncludesAudio = true
            videoMaximumSizeMB = 24
            imageMaximumSizeMB = 10
        case .highQuality:
            imageResizePreset = .max4096
            imageQuality = 0.92
            imageFileOutputFormat = .original
            stripImageMetadata = false
            pngOptimizationMode = .lossless
            videoOutputPreset = .high1080p
            videoCodecPreference = .automatic
            videoBitrateTarget = .highQuality
            videoFrameRate = .original
        case .emailAttachment:
            imageResizePreset = .max1920
            imageQuality = 0.72
            imageFileOutputFormat = .jpeg
            stripImageMetadata = true
            pngOptimizationMode = .smartLossy
            videoOutputPreset = .compact10MB
            videoCodecPreference = .h264
            videoBitrateTarget = .economy
            videoFrameRate = .fps30
            imageMaximumSizeMB = 10
        case .webPublishing:
            imageResizePreset = .max2560
            imageQuality = 0.82
            imageFileOutputFormat = .webP
            stripImageMetadata = true
            pngOptimizationMode = .smartLossy
            videoOutputPreset = .standard720p
            videoCodecPreference = .h264
            videoBitrateTarget = .balanced
            videoFrameRate = .fps30
        case .silentTutorial:
            imageResizePreset = .max2560
            imageQuality = 0.84
            imageFileOutputFormat = .original
            stripImageMetadata = false
            pngOptimizationMode = .smartLossy
            videoOutputPreset = .standard720p
            videoCodecPreference = .h264
            videoBitrateTarget = .balanced
            videoFrameRate = .fps30
            videoIncludesAudio = false
            videoMaximumSizeMB = nil
        case .archive:
            imageResizePreset = .max4096
            imageQuality = 0.96
            imageFileOutputFormat = .original
            stripImageMetadata = false
            pngOptimizationMode = .lossless
            videoOutputPreset = .high1080p
            videoCodecPreference = .hevc
            videoBitrateTarget = .highQuality
            videoFrameRate = .original
        }
        return SavedCompressionProfile(
            name: title,
            imageResizePreset: imageResizePreset,
            imageQuality: imageQuality,
            imageFileOutputFormat: imageFileOutputFormat,
            stripImageMetadata: stripImageMetadata,
            videoOutputPreset: videoOutputPreset,
            videoCodecPreference: videoCodecPreference,
            videoBitrateTarget: videoBitrateTarget,
            videoFrameRate: videoFrameRate,
            videoIncludesAudio: videoIncludesAudio,
            videoMaximumSizeMB: videoMaximumSizeMB,
            imageMaximumSizeMB: imageMaximumSizeMB,
            pngOptimizationMode: pngOptimizationMode
        )
    }
}

enum CompressionOutputDestination: String, CaseIterable, Codable, Identifiable, Sendable {
    case appDefault
    case sameAsSource

    var id: String { rawValue }

    func resolveDirectory(configuredOutputFolder: URL?, sourceURL: URL) -> URL {
        if self == .appDefault, let configuredOutputFolder { return configuredOutputFolder }
        return sourceURL.deletingLastPathComponent()
    }
}

enum CompressionProfileReference {
    static let currentIdentifier = "current"

    static func identifier(for scenario: CompressionScenario) -> String {
        "scenario:\(scenario.rawValue)"
    }

    static func identifier(for profile: SavedCompressionProfile) -> String {
        "saved:\(profile.id.uuidString)"
    }

    static func isCurrent(_ identifier: String) -> Bool {
        identifier == currentIdentifier
    }

    static func resolve(_ identifier: String, savedProfiles: [SavedCompressionProfile]) -> SavedCompressionProfile? {
        if identifier.hasPrefix("scenario:"),
           let scenario = CompressionScenario(rawValue: String(identifier.dropFirst("scenario:".count))) {
            return scenario.profile
        }
        guard identifier.hasPrefix("saved:"),
              let id = UUID(uuidString: String(identifier.dropFirst("saved:".count))) else { return nil }
        return savedProfiles.first(where: { $0.id == id })
    }
}

struct SavedCompressionProfile: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var imageResizePreset: ImageResizePreset
    var imageQuality: Double
    var imageMaximumSizeMB: Double?
    var imageFileOutputFormat: ImageFileOutputFormat
    var stripImageMetadata: Bool
    var videoOutputPreset: VideoOutputPreset
    var videoCodecPreference: VideoCodecPreference
    var videoBitrateTarget: VideoBitrateTarget
    var videoFrameRate: VideoFrameRate
    var videoIncludesAudio: Bool
    var videoMaximumSizeMB: Int?
    var retinaDownscaleEnabled: Bool?
    var gifConversionEnabled: Bool?
    var pngOptimizationMode: PNGOptimizationMode?

    init(id: UUID = UUID(), name: String, imageResizePreset: ImageResizePreset, imageQuality: Double,
         imageFileOutputFormat: ImageFileOutputFormat, stripImageMetadata: Bool, videoOutputPreset: VideoOutputPreset,
         videoCodecPreference: VideoCodecPreference, videoBitrateTarget: VideoBitrateTarget,
         videoFrameRate: VideoFrameRate, videoIncludesAudio: Bool, videoMaximumSizeMB: Int? = nil,
         retinaDownscaleEnabled: Bool? = nil, gifConversionEnabled: Bool? = nil,
         imageMaximumSizeMB: Double? = nil, pngOptimizationMode: PNGOptimizationMode? = nil) {
        self.id = id
        self.name = name
        self.imageResizePreset = imageResizePreset
        self.imageQuality = imageQuality
        self.imageFileOutputFormat = imageFileOutputFormat
        self.stripImageMetadata = stripImageMetadata
        self.videoOutputPreset = videoOutputPreset
        self.videoCodecPreference = videoCodecPreference
        self.videoBitrateTarget = videoBitrateTarget
        self.videoFrameRate = videoFrameRate
        self.videoIncludesAudio = videoIncludesAudio
        self.videoMaximumSizeMB = videoMaximumSizeMB
        self.imageMaximumSizeMB = ImageOutputSizeLimit.bytes(for: imageMaximumSizeMB) == nil ? nil : imageMaximumSizeMB
        self.retinaDownscaleEnabled = retinaDownscaleEnabled
        self.gifConversionEnabled = gifConversionEnabled
        self.pngOptimizationMode = pngOptimizationMode
    }

    var requiredProFeature: ProFeature? {
        if imageFileOutputFormat == .webP { return .fileWebPOutput }
        if retinaDownscaleEnabled == true { return .retinaDownscale }
        if gifConversionEnabled == true { return .gifConversion }
        return nil
    }
}

enum DropZoneDockPosition: String, CaseIterable, Identifiable, Codable, Sendable, Equatable {
    case topNotch
    case leftEdge
    case rightEdge
    case floating

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topNotch: return "顶部刘海"
        case .leftEdge: return "屏幕左侧"
        case .rightEdge: return "屏幕右侧"
        case .floating: return "自由悬浮"
        }
    }

    var systemImage: String {
        switch self {
        case .topNotch: return "dock.rectangle"
        case .leftEdge: return "sidebar.left"
        case .rightEdge: return "sidebar.right"
        case .floating: return "macwindow.on.rectangle"
        }
    }
}

@MainActor
final class RulesSettings: ObservableObject {
    static let maximumAutomationRecipeCount = 20

    @Published private(set) var clipboardMonitoringEnabled: Bool
    @Published private(set) var clipboardCollectionEnabled: Bool
    @Published private(set) var folderMonitoringEnabled: Bool
    @Published private(set) var retinaDownscaleEnabled: Bool
    @Published private(set) var clipboardWebPOutputEnabled: Bool
    @Published private(set) var imageFileOutputFormat: ImageFileOutputFormat
    @Published private(set) var gifConversionEnabled: Bool
    @Published private(set) var imageResizePreset: ImageResizePreset
    @Published private(set) var imageQuality: Double
    @Published private(set) var imageMaximumSizeMB: Double?
    @Published private(set) var stripImageMetadata: Bool
    @Published private(set) var pngOptimizationMode: PNGOptimizationMode
    @Published private(set) var videoOutputPreset: VideoOutputPreset
    @Published private(set) var videoCodecPreference: VideoCodecPreference
    @Published private(set) var videoBitrateTarget: VideoBitrateTarget
    @Published private(set) var videoFrameRate: VideoFrameRate
    @Published private(set) var videoIncludesAudio: Bool
    @Published private(set) var videoMaximumSizeMB: Int?
    @Published private(set) var notificationsEnabled: Bool
    @Published private(set) var completionSoundEnabled: Bool
    @Published private(set) var completionSoundName: String
    @Published private(set) var hapticFeedbackEnabled: Bool
    @Published private(set) var globalHotkeysEnabled: Bool
    @Published private(set) var preserveFolderStructure: Bool
    @Published private(set) var cacheRetentionPolicy: CacheRetentionPolicy
    @Published private(set) var cacheMaxSizeMB: CacheSizeLimit
    @Published private(set) var dropZoneDockPosition: DropZoneDockPosition
    @Published private(set) var dropZoneShakeToSummonEnabled: Bool
    @Published private(set) var dropZonePinned: Bool
    @Published private(set) var dropZoneAlwaysOnEdge: Bool
    @Published private(set) var dropZoneEdgeVerticalRatio: Double
    @Published private(set) var replaceOriginalByDefault: Bool
    @Published private(set) var toggleDropZoneShortcut: HotKeyShortcut?
    @Published private(set) var compressClipboardShortcut: HotKeyShortcut?
    @Published private(set) var activeScenarioIdentifier: String?
    @Published private(set) var savedProfiles: [SavedCompressionProfile]
    @Published private(set) var automationRecipes: [AutomationWorkflowRecipe]

    private let defaults: UserDefaults
    private var isApplyingProfile = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        clipboardMonitoringEnabled = defaults.object(forKey: "clipboardMonitoringEnabled") as? Bool ?? true
        clipboardCollectionEnabled = defaults.object(forKey: "clipboardCollectionEnabled") as? Bool ?? false
        folderMonitoringEnabled = defaults.object(forKey: "folderMonitoringEnabled") as? Bool ?? true
        retinaDownscaleEnabled = defaults.bool(forKey: "retinaDownscaleEnabled")
        let legacyWebPOutputEnabled = defaults.bool(forKey: "webPOutputEnabled")
        clipboardWebPOutputEnabled = defaults.object(forKey: "clipboardWebPOutputEnabled") as? Bool ?? legacyWebPOutputEnabled
        let storedFileOutputFormat = defaults.string(forKey: "imageFileOutputFormat")
        imageFileOutputFormat = ImageFileOutputFormat(rawValue: storedFileOutputFormat ?? "")
            ?? ((defaults.object(forKey: "fileWebPOutputEnabled") as? Bool ?? legacyWebPOutputEnabled) ? .webP : .original)
        gifConversionEnabled = defaults.bool(forKey: "gifConversionEnabled")
        imageResizePreset = ImageResizePreset(rawValue: defaults.string(forKey: "imageResizePreset") ?? "") ?? .original
        imageQuality = min(0.96, max(0.4, defaults.object(forKey: "imageQuality") as? Double ?? 0.88))
        let savedImageMaximumSizeMB = defaults.object(forKey: "imageMaximumSizeMB") as? Double
        imageMaximumSizeMB = ImageOutputSizeLimit.bytes(for: savedImageMaximumSizeMB) == nil ? nil : savedImageMaximumSizeMB
        stripImageMetadata = defaults.bool(forKey: "stripImageMetadata")
        pngOptimizationMode = PNGOptimizationMode(rawValue: defaults.string(forKey: "pngOptimizationMode") ?? "") ?? .smartLossy
        videoOutputPreset = VideoOutputPreset(rawValue: defaults.string(forKey: "videoOutputPreset") ?? "") ?? .standard720p
        videoCodecPreference = VideoCodecPreference(rawValue: defaults.string(forKey: "videoCodecPreference") ?? "") ?? .automatic
        videoBitrateTarget = VideoBitrateTarget(rawValue: defaults.integer(forKey: "videoBitrateTarget")) ?? .automatic
        videoFrameRate = VideoFrameRate(rawValue: defaults.integer(forKey: "videoFrameRate")) ?? .original
        videoIncludesAudio = defaults.object(forKey: "videoIncludesAudio") as? Bool ?? true
        let savedMaximumSizeMB = defaults.object(forKey: "videoMaximumSizeMB") as? Int
        videoMaximumSizeMB = savedMaximumSizeMB.flatMap { (1...5_000).contains($0) ? $0 : nil }
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        completionSoundEnabled = defaults.object(forKey: "completionSoundEnabled") as? Bool ?? true
        completionSoundName = defaults.string(forKey: "completionSoundName") ?? CompressionFeedbackSound.pop.rawValue
        hapticFeedbackEnabled = defaults.object(forKey: "hapticFeedbackEnabled") as? Bool ?? true
        globalHotkeysEnabled = defaults.object(forKey: "globalHotkeysEnabled") as? Bool ?? true
        preserveFolderStructure = defaults.object(forKey: "preserveFolderStructure") as? Bool ?? true
        cacheRetentionPolicy = CacheRetentionPolicy(rawValue: defaults.string(forKey: "cacheRetentionPolicy") ?? "") ?? .oneDay
        cacheMaxSizeMB = CacheSizeLimit(rawValue: defaults.integer(forKey: "cacheMaxSizeMB")) ?? .mb500
        dropZoneDockPosition = DropZoneDockPosition(rawValue: defaults.string(forKey: "dropZoneDockPosition") ?? "") ?? .topNotch
        dropZoneShakeToSummonEnabled = defaults.object(forKey: "dropZoneShakeToSummonEnabled") as? Bool ?? true
        dropZonePinned = defaults.object(forKey: "dropZonePinned") as? Bool ?? false
        dropZoneAlwaysOnEdge = defaults.object(forKey: "dropZoneAlwaysOnEdge") as? Bool ?? true
        let storedRatio = defaults.object(forKey: "dropZoneEdgeVerticalRatio") as? Double ?? 0.55
        dropZoneEdgeVerticalRatio = min(0.88, max(0.12, storedRatio))
        replaceOriginalByDefault = defaults.object(forKey: "replaceOriginalByDefault") as? Bool ?? false
        toggleDropZoneShortcut = Self.loadShortcut(
            from: defaults,
            dataKey: "toggleDropZoneShortcut",
            customizedKey: "hasCustomToggleDropZoneShortcut",
            defaultValue: .defaultToggleDropZone
        )
        compressClipboardShortcut = Self.loadShortcut(
            from: defaults,
            dataKey: "compressClipboardShortcut",
            customizedKey: "hasCustomCompressClipboardShortcut",
            defaultValue: .defaultCompressClipboard
        )
        activeScenarioIdentifier = defaults.string(forKey: "activeScenarioIdentifier")
        if let data = defaults.data(forKey: "savedCompressionProfiles"),
           let profiles = try? PropertyListDecoder().decode([SavedCompressionProfile].self, from: data) {
            savedProfiles = profiles
        } else {
            savedProfiles = []
        }
        if let data = defaults.data(forKey: "automationWorkflowRecipes"),
           let recipes = try? PropertyListDecoder().decode([AutomationWorkflowRecipe].self, from: data) {
            automationRecipes = Array(recipes.prefix(Self.maximumAutomationRecipeCount))
        } else {
            automationRecipes = []
        }
    }

    var clipboardImageOptions: ImageCompressionOptions {
        ImageCompressionOptions(
            resizeRetinaTo1x: retinaDownscaleEnabled,
            outputWebP: clipboardWebPOutputEnabled,
            outputTypeIdentifier: nil,
            maxPixelDimension: imageResizePreset.maxPixelDimension,
            jpegQuality: imageQuality,
            stripMetadata: stripImageMetadata,
            maximumOutputSizeMB: imageMaximumSizeMB,
            pngOptimizationMode: pngOptimizationMode,
            autoSelectSmallestFormat: false,
            allowWebPInAutoSmallest: false
        )
    }

    var fileImageOptions: ImageCompressionOptions {
        ImageCompressionOptions(
            resizeRetinaTo1x: retinaDownscaleEnabled,
            outputWebP: imageFileOutputFormat == .webP,
            outputTypeIdentifier: imageFileOutputFormat.typeIdentifier,
            maxPixelDimension: imageResizePreset.maxPixelDimension,
            jpegQuality: imageQuality,
            stripMetadata: stripImageMetadata,
            maximumOutputSizeMB: imageMaximumSizeMB,
            pngOptimizationMode: pngOptimizationMode,
            autoSelectSmallestFormat: imageFileOutputFormat == .autoSmallest,
            allowWebPInAutoSmallest: false
        )
    }

    var fileWebPOutputEnabled: Bool { imageFileOutputFormat == .webP }

    func isEnabled(_ feature: ProFeature) -> Bool {
        switch feature {
        case .retinaDownscale: return retinaDownscaleEnabled
        case .clipboardWebPOutput: return clipboardWebPOutputEnabled
        case .fileWebPOutput: return imageFileOutputFormat == .webP
        case .gifConversion: return gifConversionEnabled
        }
    }

    func setClipboardMonitoringEnabled(_ enabled: Bool) {
        clipboardMonitoringEnabled = enabled
        defaults.set(enabled, forKey: "clipboardMonitoringEnabled")
    }

    func setClipboardCollectionEnabled(_ enabled: Bool) {
        clipboardCollectionEnabled = enabled
        defaults.set(enabled, forKey: "clipboardCollectionEnabled")
    }

    func setFolderMonitoringEnabled(_ enabled: Bool) {
        folderMonitoringEnabled = enabled
        defaults.set(enabled, forKey: "folderMonitoringEnabled")
    }

    func setGlobalHotkeysEnabled(_ enabled: Bool) {
        globalHotkeysEnabled = enabled
        defaults.set(enabled, forKey: "globalHotkeysEnabled")
    }

    func setPreserveFolderStructure(_ enabled: Bool) {
        preserveFolderStructure = enabled
        defaults.set(enabled, forKey: "preserveFolderStructure")
    }

    func setCacheRetentionPolicy(_ policy: CacheRetentionPolicy) {
        cacheRetentionPolicy = policy
        defaults.set(policy.rawValue, forKey: "cacheRetentionPolicy")
    }

    func setCacheMaxSizeMB(_ limit: CacheSizeLimit) {
        cacheMaxSizeMB = limit
        defaults.set(limit.rawValue, forKey: "cacheMaxSizeMB")
    }

    func setDropZoneDockPosition(_ position: DropZoneDockPosition) {
        dropZoneDockPosition = position
        defaults.set(position.rawValue, forKey: "dropZoneDockPosition")
    }

    func setDropZoneShakeToSummonEnabled(_ enabled: Bool) {
        dropZoneShakeToSummonEnabled = enabled
        defaults.set(enabled, forKey: "dropZoneShakeToSummonEnabled")
    }

    func setDropZonePinned(_ pinned: Bool) {
        dropZonePinned = pinned
        defaults.set(pinned, forKey: "dropZonePinned")
    }

    func setDropZoneAlwaysOnEdge(_ enabled: Bool) {
        dropZoneAlwaysOnEdge = enabled
        defaults.set(enabled, forKey: "dropZoneAlwaysOnEdge")
    }

    func setDropZoneEdgeVerticalRatio(_ ratio: Double) {
        let clamped = min(0.88, max(0.12, ratio))
        dropZoneEdgeVerticalRatio = clamped
        defaults.set(clamped, forKey: "dropZoneEdgeVerticalRatio")
    }

    func setReplaceOriginalByDefault(_ replace: Bool) {
        replaceOriginalByDefault = replace
        defaults.set(replace, forKey: "replaceOriginalByDefault")
    }

    func setToggleDropZoneShortcut(_ shortcut: HotKeyShortcut?) {
        toggleDropZoneShortcut = shortcut
        Self.saveShortcut(
            shortcut,
            to: defaults,
            dataKey: "toggleDropZoneShortcut",
            customizedKey: "hasCustomToggleDropZoneShortcut"
        )
    }

    func setCompressClipboardShortcut(_ shortcut: HotKeyShortcut?) {
        compressClipboardShortcut = shortcut
        Self.saveShortcut(
            shortcut,
            to: defaults,
            dataKey: "compressClipboardShortcut",
            customizedKey: "hasCustomCompressClipboardShortcut"
        )
    }

    private static func loadShortcut(
        from defaults: UserDefaults,
        dataKey: String,
        customizedKey: String,
        defaultValue: HotKeyShortcut
    ) -> HotKeyShortcut? {
        if defaults.bool(forKey: customizedKey) {
            guard let data = defaults.data(forKey: dataKey) else { return nil }
            return try? JSONDecoder().decode(HotKeyShortcut.self, from: data)
        }
        return defaultValue
    }

    private static func saveShortcut(
        _ shortcut: HotKeyShortcut?,
        to defaults: UserDefaults,
        dataKey: String,
        customizedKey: String
    ) {
        defaults.set(true, forKey: customizedKey)
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: dataKey)
        } else {
            defaults.removeObject(forKey: dataKey)
        }
    }

    func set(_ feature: ProFeature, enabled: Bool) {
        switch feature {
        case .retinaDownscale:
            retinaDownscaleEnabled = enabled
            defaults.set(enabled, forKey: "retinaDownscaleEnabled")
        case .clipboardWebPOutput:
            clipboardWebPOutputEnabled = enabled
            defaults.set(enabled, forKey: "clipboardWebPOutputEnabled")
        case .fileWebPOutput:
            if enabled {
                setImageFileOutputFormat(.webP)
            } else if imageFileOutputFormat == .webP {
                setImageFileOutputFormat(.original)
            }
        case .gifConversion:
            gifConversionEnabled = enabled
            defaults.set(enabled, forKey: "gifConversionEnabled")
        }
    }

    func setVideoOutputPreset(_ preset: VideoOutputPreset) {
        videoOutputPreset = preset
        defaults.set(preset.rawValue, forKey: "videoOutputPreset")
        clearActiveScenarioIfManualChange()
    }

    func setVideoCodecPreference(_ preference: VideoCodecPreference) {
        videoCodecPreference = preference
        defaults.set(preference.rawValue, forKey: "videoCodecPreference")
        clearActiveScenarioIfManualChange()
    }

    func setVideoBitrateTarget(_ target: VideoBitrateTarget) {
        videoBitrateTarget = target
        defaults.set(target.rawValue, forKey: "videoBitrateTarget")
        clearActiveScenarioIfManualChange()
    }

    func setVideoFrameRate(_ frameRate: VideoFrameRate) {
        videoFrameRate = frameRate
        defaults.set(frameRate.rawValue, forKey: "videoFrameRate")
        clearActiveScenarioIfManualChange()
    }

    func setVideoIncludesAudio(_ includesAudio: Bool) {
        videoIncludesAudio = includesAudio
        defaults.set(includesAudio, forKey: "videoIncludesAudio")
        clearActiveScenarioIfManualChange()
    }

    func setVideoMaximumSizeMB(_ sizeMB: Int?) {
        let validSizeMB = sizeMB.flatMap { (1...5_000).contains($0) ? $0 : nil }
        videoMaximumSizeMB = validSizeMB
        if let validSizeMB {
            defaults.set(validSizeMB, forKey: "videoMaximumSizeMB")
        } else {
            defaults.removeObject(forKey: "videoMaximumSizeMB")
        }
        clearActiveScenarioIfManualChange()
    }

    func setImageResizePreset(_ preset: ImageResizePreset) {
        imageResizePreset = preset
        defaults.set(preset.rawValue, forKey: "imageResizePreset")
        clearActiveScenarioIfManualChange()
    }

    func setImageFileOutputFormat(_ format: ImageFileOutputFormat) {
        imageFileOutputFormat = format
        defaults.set(format.rawValue, forKey: "imageFileOutputFormat")
        defaults.set(format == .webP, forKey: "fileWebPOutputEnabled")
        clearActiveScenarioIfManualChange()
    }

    func setImageQuality(_ quality: Double) {
        imageQuality = min(0.96, max(0.4, quality))
        defaults.set(imageQuality, forKey: "imageQuality")
        clearActiveScenarioIfManualChange()
    }

    func setImageMaximumSizeMB(_ sizeMB: Double?) {
        let validSizeMB = sizeMB.flatMap { ImageOutputSizeLimit.bytes(for: $0) == nil ? nil : $0 }
        imageMaximumSizeMB = validSizeMB
        if let validSizeMB {
            defaults.set(validSizeMB, forKey: "imageMaximumSizeMB")
        } else {
            defaults.removeObject(forKey: "imageMaximumSizeMB")
        }
        clearActiveScenarioIfManualChange()
    }

    func setStripImageMetadata(_ enabled: Bool) {
        stripImageMetadata = enabled
        defaults.set(enabled, forKey: "stripImageMetadata")
        clearActiveScenarioIfManualChange()
    }

    func setPNGOptimizationMode(_ mode: PNGOptimizationMode) {
        pngOptimizationMode = mode
        defaults.set(mode.rawValue, forKey: "pngOptimizationMode")
        clearActiveScenarioIfManualChange()
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        notificationsEnabled = enabled
        defaults.set(enabled, forKey: "notificationsEnabled")
    }

    func setCompletionSoundEnabled(_ enabled: Bool) {
        completionSoundEnabled = enabled
        defaults.set(enabled, forKey: "completionSoundEnabled")
    }

    func setCompletionSoundName(_ name: String) {
        completionSoundName = name
        defaults.set(name, forKey: "completionSoundName")
    }

    func setHapticFeedbackEnabled(_ enabled: Bool) {
        hapticFeedbackEnabled = enabled
        defaults.set(enabled, forKey: "hapticFeedbackEnabled")
    }

    func applyScenario(_ scenario: CompressionScenario) {
        apply(scenario.profile)
        setActiveScenarioIdentifier(CompressionProfileReference.identifier(for: scenario))
    }

    var activeScenario: CompressionScenario? {
        if let activeScenarioIdentifier {
            if activeScenarioIdentifier.hasPrefix("scenario:"),
               let scenario = CompressionScenario(rawValue: String(activeScenarioIdentifier.dropFirst("scenario:".count))) {
                return scenario
            }
            // A saved profile keeps its own identity even when its values happen to match a built-in
            // scenario. Falling back to value matching here would hide the profile name and make the
            // matching scenario look selected (so switching to it would be treated as a no-op).
            if activeScenarioIdentifier.hasPrefix("saved:") {
                return nil
            }
        }
        return CompressionScenario.allCases.first { matchesProfile($0.profile) }
    }

    var activeSavedProfile: SavedCompressionProfile? {
        guard let activeScenarioIdentifier,
              activeScenarioIdentifier.hasPrefix("saved:"),
              let id = UUID(uuidString: String(activeScenarioIdentifier.dropFirst("saved:".count))) else {
            return nil
        }
        return savedProfiles.first(where: { $0.id == id })
    }

    var activeScenarioDisplayTitle: String {
        if let scenario = activeScenario {
            return L10n.tr(scenario.title)
        }
        if let saved = activeSavedProfile {
            return saved.name
        }
        return L10n.tr("自定义")
    }

    private func matchesProfile(_ profile: SavedCompressionProfile) -> Bool {
        return imageResizePreset == profile.imageResizePreset
            && abs(imageQuality - profile.imageQuality) < 0.001
            && imageMaximumSizeMB == profile.imageMaximumSizeMB
            && imageFileOutputFormat == profile.imageFileOutputFormat
            && stripImageMetadata == profile.stripImageMetadata
            && pngOptimizationMode == (profile.pngOptimizationMode ?? .smartLossy)
            && videoOutputPreset == profile.videoOutputPreset
            && videoCodecPreference == profile.videoCodecPreference
            && videoBitrateTarget == profile.videoBitrateTarget
            && videoFrameRate == profile.videoFrameRate
            && videoIncludesAudio == profile.videoIncludesAudio
            && videoMaximumSizeMB == profile.videoMaximumSizeMB
    }

    private func setActiveScenarioIdentifier(_ identifier: String?) {
        activeScenarioIdentifier = identifier
        if let identifier {
            defaults.set(identifier, forKey: "activeScenarioIdentifier")
        } else {
            defaults.removeObject(forKey: "activeScenarioIdentifier")
        }
    }

    private func clearActiveScenarioIfManualChange() {
        guard !isApplyingProfile else { return }
        setActiveScenarioIdentifier(nil)
    }

    @discardableResult
    func saveCurrentProfile(name: String) -> SavedCompressionProfile? {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty else { return nil }
        let profile = SavedCompressionProfile(
            name: normalizedName,
            imageResizePreset: imageResizePreset,
            imageQuality: imageQuality,
            imageFileOutputFormat: imageFileOutputFormat,
            stripImageMetadata: stripImageMetadata,
            videoOutputPreset: videoOutputPreset,
            videoCodecPreference: videoCodecPreference,
            videoBitrateTarget: videoBitrateTarget,
            videoFrameRate: videoFrameRate,
            videoIncludesAudio: videoIncludesAudio,
            videoMaximumSizeMB: videoMaximumSizeMB,
            retinaDownscaleEnabled: retinaDownscaleEnabled,
            gifConversionEnabled: gifConversionEnabled,
            imageMaximumSizeMB: imageMaximumSizeMB,
            pngOptimizationMode: pngOptimizationMode
        )
        savedProfiles.append(profile)
        persistProfiles()
        setActiveScenarioIdentifier(CompressionProfileReference.identifier(for: profile))
        return profile
    }

    func apply(_ profile: SavedCompressionProfile) {
        isApplyingProfile = true
        defer { isApplyingProfile = false }
        setImageResizePreset(profile.imageResizePreset)
        setImageQuality(profile.imageQuality)
        setImageMaximumSizeMB(profile.imageMaximumSizeMB)
        setImageFileOutputFormat(profile.imageFileOutputFormat)
        setStripImageMetadata(profile.stripImageMetadata)
        setPNGOptimizationMode(profile.pngOptimizationMode ?? .smartLossy)
        setVideoOutputPreset(profile.videoOutputPreset)
        setVideoCodecPreference(profile.videoCodecPreference)
        setVideoBitrateTarget(profile.videoBitrateTarget)
        setVideoFrameRate(profile.videoFrameRate)
        setVideoIncludesAudio(profile.videoIncludesAudio)
        setVideoMaximumSizeMB(profile.videoMaximumSizeMB)
        if let enabled = profile.retinaDownscaleEnabled { set(.retinaDownscale, enabled: enabled) }
        if let enabled = profile.gifConversionEnabled { set(.gifConversion, enabled: enabled) }
        if savedProfiles.contains(where: { $0.id == profile.id }) {
            setActiveScenarioIdentifier(CompressionProfileReference.identifier(for: profile))
        } else {
            setActiveScenarioIdentifier(nil)
        }
    }

    func deleteProfile(_ id: UUID) {
        savedProfiles.removeAll { $0.id == id }
        persistProfiles()
        if activeScenarioIdentifier == "saved:\(id.uuidString)" {
            setActiveScenarioIdentifier(nil)
        }
    }

    @discardableResult
    func saveAutomationRecipe(name: String, rule: FolderWatchRule) -> AutomationWorkflowRecipe? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              trimmedName.count <= 40,
              rule.filenameContains.count <= 80,
              rule.maximumFileSizeMB.map({ $0 > 0 }) ?? true,
              rule.outputNameTemplate.count <= 120,
              rule.usesCurrentCompressionProfile
                || rule.resolvedCompressionProfile(savedProfiles: savedProfiles) != nil else { return nil }
        let normalizedName = trimmedName

        var normalizedRule = rule
        normalizedRule.filenameContains = rule.filenameContains.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedRule.outputNameTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            normalizedRule.outputNameTemplate = "{name}-compressed"
        }
        let existingIndex = automationRecipes.firstIndex {
            $0.name.localizedCaseInsensitiveCompare(normalizedName) == .orderedSame
        }
        guard existingIndex != nil || automationRecipes.count < Self.maximumAutomationRecipeCount else { return nil }

        let recipe = AutomationWorkflowRecipe(
            id: existingIndex.map { automationRecipes[$0].id } ?? UUID(),
            name: normalizedName,
            rule: normalizedRule
        )
        if let existingIndex {
            automationRecipes[existingIndex] = recipe
        } else {
            automationRecipes.insert(recipe, at: 0)
        }
        persistAutomationRecipes()
        return recipe
    }

    func deleteAutomationRecipe(_ id: UUID) {
        automationRecipes.removeAll { $0.id == id }
        persistAutomationRecipes()
    }

    private func persistProfiles() {
        defaults.set(try? PropertyListEncoder().encode(savedProfiles), forKey: "savedCompressionProfiles")
    }

    private func persistAutomationRecipes() {
        defaults.set(try? PropertyListEncoder().encode(automationRecipes), forKey: "automationWorkflowRecipes")
    }

    func disableProFeatures() {
        set(.retinaDownscale, enabled: false)
        set(.clipboardWebPOutput, enabled: false)
        set(.fileWebPOutput, enabled: false)
        set(.gifConversion, enabled: false)
    }
}
