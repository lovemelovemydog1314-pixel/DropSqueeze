import AppIntents
import UniformTypeIdentifiers

enum ShortcutVideoPreset: String, AppEnum {
    case compact10MB
    case share25MB
    case standard720p
    case high1080p

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "视频预设覆盖")

    static var caseDisplayRepresentations: [ShortcutVideoPreset: DisplayRepresentation] = [
        .compact10MB: DisplayRepresentation(title: "最多 10 MB"),
        .share25MB: DisplayRepresentation(title: "最多 25 MB"),
        .standard720p: DisplayRepresentation(title: "标准 720p"),
        .high1080p: DisplayRepresentation(title: "清晰 1080p")
    ]

    var outputPreset: VideoOutputPreset {
        VideoOutputPreset(rawValue: rawValue) ?? .standard720p
    }
}

enum ShortcutOutputDestination: String, AppEnum {
    case appDefault
    case sameAsSource

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "输出位置")

    static var caseDisplayRepresentations: [ShortcutOutputDestination: DisplayRepresentation] = [
        .appDefault: DisplayRepresentation(title: "DropSqueeze 当前保存位置"),
        .sameAsSource: DisplayRepresentation(title: "与原件放在一起")
    ]

    var modelValue: CompressionOutputDestination {
        CompressionOutputDestination(rawValue: rawValue) ?? .appDefault
    }
}

struct ShortcutCompressionProfile: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "压缩配置")
    static var defaultQuery = ShortcutCompressionProfileQuery()

    let id: String
    let displayName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: displayName))
    }

    static let current = ShortcutCompressionProfile(
        id: CompressionProfileReference.currentIdentifier,
        displayName: "使用当前设置"
    )
}

struct ShortcutCompressionProfileQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ShortcutCompressionProfile] {
        let available = await Self.availableProfiles()
        let identifierSet = Set(identifiers)
        return available.filter { identifierSet.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ShortcutCompressionProfile] {
        await Self.availableProfiles()
    }

    func defaultResult() async -> ShortcutCompressionProfile? {
        .current
    }

    private static func availableProfiles() async -> [ShortcutCompressionProfile] {
        await MainActor.run {
            let scenarios = CompressionScenario.allCases.map { scenario in
                ShortcutCompressionProfile(
                    id: CompressionProfileReference.identifier(for: scenario),
                    displayName: scenario.title
                )
            }
            let profiles = AppModel.shared?.settings.savedProfiles ?? RulesSettings().savedProfiles
            let savedProfiles = profiles.map { profile in
                ShortcutCompressionProfile(
                    id: CompressionProfileReference.identifier(for: profile),
                    displayName: profile.name
                )
            }
            return [.current] + scenarios + savedProfiles
        }
    }
}

struct CompressMediaFilesIntent: AppIntent {
    static var title: LocalizedStringResource = "压缩媒体文件"
    static var description = IntentDescription("选择场景或已保存配置，为图片和视频设定体积上限及输出位置；原文件始终保留。")
    static var openAppWhenRun = true

    @Parameter(
        title: "要压缩的文件",
        supportedTypeIdentifiers: ["public.image", "public.movie", "com.adobe.pdf"]
    )
    var files: [IntentFile]

    @Parameter(title: "压缩配置", default: nil)
    var profile: ShortcutCompressionProfile?

    @Parameter(title: "视频预设覆盖", default: nil)
    var videoPreset: ShortcutVideoPreset?

    @Parameter(title: "视频最大体积（MB）", default: nil)
    var maximumVideoSizeMB: Int?

    @Parameter(title: "图片最大体积（MB）", default: nil)
    var maximumImageSizeMB: Double?

    @Parameter(title: "输出位置", default: .appDefault)
    var outputDestination: ShortcutOutputDestination

    static var parameterSummary: some ParameterSummary {
        Summary("压缩 \(\.$files)，使用 \(\.$profile)，视频预设 \(\.$videoPreset)，图片上限 \(\.$maximumImageSizeMB) MB，视频上限 \(\.$maximumVideoSizeMB) MB，保存到 \(\.$outputDestination)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let tempInputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dropsqueeze-shortcut-input-\(UUID().uuidString)", isDirectory: true)
        var createdTempInputDir = false
        defer { if createdTempInputDir { try? FileManager.default.removeItem(at: tempInputDir) } }

        let inputURLs: [URL] = try files.map { file in
            if let url = file.fileURL { return url }
            guard !file.data.isEmpty else {
                throw ShortcutIntentError.unavailableFiles
            }
            if !createdTempInputDir {
                try FileManager.default.createDirectory(at: tempInputDir, withIntermediateDirectories: true)
                createdTempInputDir = true
            }
            let ext = file.type?.preferredFilenameExtension ?? "bin"
            let sanitized = Self.sanitizedFilename(file.filename)
            let filename = (sanitized as NSString).pathExtension.isEmpty ? "\(sanitized).\(ext)" : sanitized
            let tempURL = tempInputDir.appendingPathComponent("\(UUID().uuidString)-\(filename)")
            try file.data.write(to: tempURL, options: .atomic)
            return tempURL
        }

        let outputURLs = try await ShortcutCompressionBridge.compress(
            inputURLs,
            profileIdentifier: profile?.id ?? CompressionProfileReference.currentIdentifier,
            videoPresetOverride: videoPreset?.outputPreset,
            maximumVideoSizeMB: maximumVideoSizeMB,
            maximumImageSizeMB: maximumImageSizeMB,
            outputDestination: outputDestination.modelValue
        )
        let scopedOutputFolder = outputDestination == .appDefault
            ? await MainActor.run { AppModel.shared?.outputFolderURL }
            : nil
        var createdStagedURLs: [URL] = []
        do {
            let outputs = try outputURLs.map { url -> IntentFile in
                let sanitizedName = Self.sanitizedFilename(url.lastPathComponent)
                let stagedURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dropsqueeze-shortcut-output-\(UUID().uuidString)-\(sanitizedName)")
                let startedFolder = scopedOutputFolder?.startAccessingSecurityScopedResource() ?? false
                let startedFile = url.startAccessingSecurityScopedResource()
                defer {
                    if startedFile { url.stopAccessingSecurityScopedResource() }
                    if startedFolder { scopedOutputFolder?.stopAccessingSecurityScopedResource() }
                }
                try FileManager.default.copyItem(at: url, to: stagedURL)
                createdStagedURLs.append(stagedURL)
                var file = IntentFile(
                    fileURL: stagedURL,
                    filename: url.lastPathComponent,
                    type: UTType(filenameExtension: url.pathExtension) ?? .data
                )
                file.removedOnCompletion = true
                return file
            }
            return .result(value: outputs)
        } catch {
            for stagedURL in createdStagedURLs {
                try? FileManager.default.removeItem(at: stagedURL)
            }
            throw error
        }
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let last = (raw as NSString).lastPathComponent
        let cleaned = last
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return UUID().uuidString
        }
        return cleaned
    }
}

@MainActor
private enum ShortcutCompressionBridge {
    static func compress(
        _ urls: [URL],
        profileIdentifier: String,
        videoPresetOverride: VideoOutputPreset?,
        maximumVideoSizeMB: Int?,
        maximumImageSizeMB: Double?,
        outputDestination: CompressionOutputDestination
    ) async throws -> [URL] {
        var model = AppModel.shared
        if model == nil {
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                model = AppModel.shared
                if model != nil { break }
            }
        }
        guard let model else { throw ShortcutIntentError.appUnavailable }
        return try await model.compressShortcutFiles(
            urls,
            profileIdentifier: profileIdentifier,
            videoPresetOverride: videoPresetOverride,
            maximumVideoSizeMB: maximumVideoSizeMB,
            maximumImageSizeMB: maximumImageSizeMB,
            outputDestination: outputDestination
        )
    }
}

private enum ShortcutIntentError: LocalizedError {
    case unavailableFiles
    case appUnavailable

    var errorDescription: String? {
        switch self {
        case .unavailableFiles: return BackgroundLocalization.tr("快捷指令没有提供可访问的文件。")
        case .appUnavailable: return BackgroundLocalization.tr("DropSqueeze 尚未准备好，请重新运行快捷指令。")
        }
    }
}
