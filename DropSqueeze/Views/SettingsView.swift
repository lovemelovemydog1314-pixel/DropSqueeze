import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var l10n = LocalizationManager.shared
    @ObservedObject var settings: RulesSettings
    @ObservedObject var purchaseManager: PurchaseManager
    @State private var selectedSection = 0
    @State private var newProfileName = ""
    @State private var videoMaximumSizeText = ""
    @State private var imageMaximumSizeText = ""
    @State private var recentlyAppliedScenario: CompressionScenario?
    @State private var showingOpenSourceLicenses = false
    @FocusState private var isImageMaxSizeFocused: Bool

    private var sectionItems: [MatchedTabItem] {
        [
            MatchedTabItem(tag: 0, title: L10n.tr("常规"), icon: "gearshape"),
            MatchedTabItem(tag: 1, title: L10n.tr("压缩"), icon: "slider.horizontal.3"),
            MatchedTabItem(tag: 2, title: L10n.tr("目录"), icon: "folder"),
            MatchedTabItem(tag: 3, title: L10n.tr("自动化"), icon: "arrow.triangle.2.circlepath")
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            MatchedTabBar(items: sectionItems, selection: $selectedSection)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if selectedSection == 0 {
                        proStatusHeader
                        languageCard
                        automaticProcessingCard
                        dropZoneCard
                        privacyCard
                    } else if selectedSection == 1 {
                        presetsAndProfilesCard
                        imageAndGifCard
                        videoTranscodingCard
                        pdfAndProRulesCard
                    } else if selectedSection == 2 {
                        outputDirectoryCard
                        monitoredFoldersCard
                    } else {
                        automationRecipesCard
                        shortcutsCard
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 12)
                .animation(DesignTokens.quickSpring, value: selectedSection)
            }
        }
        .sheet(isPresented: $showingOpenSourceLicenses) {
            OpenSourceLicensesView()
        }
    }

    private var languageCard: some View {
                settingsCard(title: L10n.tr("通用与语言"), icon: "globe") {
                    HStack {
                        Text(L10n.tr("界面语言"))
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Picker("", selection: $l10n.currentLanguage) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 205)
                    }
                }


    }

    private var automaticProcessingCard: some View {
        settingsCard(title: L10n.tr("自动静默压缩"), icon: "bolt.badge.automatic.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.tr("自动压缩剪贴板图片"), isOn: Binding(
                            get: { settings.clipboardMonitoringEnabled },
                            set: { model.setClipboardMonitoringEnabled($0) }
                        ))
                        Toggle(L10n.tr("自动监控指定文件夹"), isOn: Binding(
                            get: { settings.folderMonitoringEnabled },
                            set: { model.setFolderMonitoringEnabled($0) }
                        ))
                        Toggle(L10n.tr("压缩完成后发送系统通知"), isOn: Binding(
                            get: { settings.notificationsEnabled },
                            set: { model.setNotificationsEnabled($0) }
                        ))
                        Toggle(L10n.tr("压缩完成后播放提示音"), isOn: Binding(
                            get: { settings.completionSoundEnabled },
                            set: { settings.setCompletionSoundEnabled($0) }
                        ))

                        if settings.completionSoundEnabled {
                            HStack(spacing: 8) {
                                Picker(L10n.tr("提示音效"), selection: Binding(
                                    get: { CompressionFeedbackSound(rawValue: settings.completionSoundName) ?? .pop },
                                    set: { settings.setCompletionSoundName($0.rawValue) }
                                )) {
                                    ForEach(CompressionFeedbackSound.allCases) { sound in
                                        Text(sound.title).tag(sound)
                                    }
                                }
                                .pickerStyle(.menu)

                                Button {
                                    CompressionFeedbackController.shared.playFeedback(soundName: settings.completionSoundName, haptics: false)
                                } label: {
                                    Image(systemName: "speaker.wave.2")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.iconCircle(size: 24))
                                .help(L10n.tr("试听此音效"))
                                .accessibilityLabel(L10n.tr("试听此音效"))
                            }
                            .padding(.leading, 18)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        Toggle(L10n.tr("启用触觉震动反馈 (Force Touch)"), isOn: Binding(
                            get: { settings.hapticFeedbackEnabled },
                            set: { settings.setHapticFeedbackEnabled($0) }
                        ))

                        Toggle(L10n.tr("全局快捷键压缩剪贴板 (⌘⇧C / ⌘⇧A)"), isOn: Binding(
                            get: { settings.globalHotkeysEnabled },
                            set: { model.setGlobalHotkeysEnabled($0) }
                        ))

                        Text(L10n.tr("DropSqueeze 始终保留原文件并在后台静默输出更小副本；剪贴板处理不会产生冗余文件。"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .animation(DesignTokens.quickSpring, value: settings.completionSoundEnabled)
                }

    }

    private var dropZoneCard: some View {
        settingsCard(title: L10n.tr("压缩仓"), icon: "macwindow.on.rectangle") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.tr("停靠位置"))
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { settings.dropZoneDockPosition },
                        set: { settings.setDropZoneDockPosition($0) }
                    )) {
                        ForEach(DropZoneDockPosition.allCases) { position in
                            Text(L10n.tr(position.title)).tag(position)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 170)
                }

                Toggle(L10n.tr("拖文件晃动鼠标呼出压缩仓"), isOn: Binding(
                    get: { settings.dropZoneShakeToSummonEnabled },
                    set: { settings.setDropZoneShakeToSummonEnabled($0) }
                ))

                Toggle(L10n.tr("固定压缩仓（拖出结果后不自动隐藏）"), isOn: Binding(
                    get: { settings.dropZonePinned },
                    set: { settings.setDropZonePinned($0) }
                ))

                Text(L10n.tr("开启全局快捷键后，可随时按 ⌥⇧D 显示或隐藏压缩仓。"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showingOpenSourceLicenses) {
            OpenSourceLicensesView()
        }
    }

    private var outputDirectoryCard: some View {
        settingsCard(title: L10n.tr("保存与输出目录"), icon: "folder.fill") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: model.outputFolderURL == nil ? "folder" : "folder.badge.gearshape")
                                .foregroundStyle(Color.accentColor)
                            Text(
                                model.requiresOutputFolderAuthorization
                                    ? (model.outputFolderURL?.lastPathComponent ?? L10n.tr("输出文件夹无法访问"))
                                    : (model.outputFolderURL?.lastPathComponent ?? L10n.tr("默认保存到原文件所在同级目录"))
                            )
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        if let outputFolderURL = model.outputFolderURL {
                            Text(outputFolderURL.path)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }

                        if model.requiresOutputFolderAuthorization {
                            Text(L10n.tr("请重新选择此文件夹授权，或恢复默认同级位置。"))
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                        }

                        HStack(spacing: 8) {
                            Button(L10n.tr("更改输出目录")) { model.chooseOutputFolder() }
                                .buttonStyle(.softSurface(size: .small))

                            if model.outputFolderURL != nil || model.requiresOutputFolderAuthorization {
                                Button(L10n.tr("恢复默认同级")) { model.resetOutputFolder() }
                                    .buttonStyle(.softSurface(size: .small))
                            }
                            Spacer()
                        }

                        Divider().opacity(0.3)

                        Toggle(L10n.tr("拖入文件夹时保留子目录结构"), isOn: Binding(
                            get: { settings.preserveFolderStructure },
                            set: { model.setPreserveFolderStructure($0) }
                        ))
                    }
                }

    }

    private var videoTranscodingCard: some View {
        settingsCard(title: L10n.tr("视频压制与静音转码"), icon: "film.stack.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(L10n.tr("画质预设档位"), selection: Binding(
                            get: { settings.videoOutputPreset },
                            set: { model.setVideoOutputPreset($0) }
                        )) {
                            ForEach(VideoOutputPreset.allCases) { preset in
                                Text(L10n.tr(preset.title)).tag(preset)
                            }
                        }

                        Picker(L10n.tr("视频编码格式"), selection: Binding(
                            get: { settings.videoCodecPreference },
                            set: { settings.setVideoCodecPreference($0) }
                        )) {
                            ForEach(VideoCodecPreference.allCases) { codec in
                                Text(L10n.tr(codec.title)).tag(codec)
                            }
                        }

                        Picker(L10n.tr("目标码率品质"), selection: Binding(
                            get: { settings.videoBitrateTarget },
                            set: { settings.setVideoBitrateTarget($0) }
                        )) {
                            ForEach(VideoBitrateTarget.allCases) { target in
                                Text(L10n.tr(target.title)).tag(target)
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("帧率上限限制"))
                                .font(.system(size: 11))
                            Picker("", selection: Binding(
                                get: { settings.videoFrameRate },
                                set: { settings.setVideoFrameRate($0) }
                            )) {
                                ForEach(VideoFrameRate.allCases) { rate in
                                    Text(rate == .original ? L10n.tr("保持原帧率") : L10n.tr("最高 %d fps", rate.rawValue)).tag(rate)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Toggle(L10n.tr("保留视频原音频轨道"), isOn: Binding(
                            get: { settings.videoIncludesAudio },
                            set: { settings.setVideoIncludesAudio($0) }
                        ))

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L10n.tr("自定义体积上限"))
                                .font(.system(size: 11))
                            HStack(spacing: 8) {
                                TextField(L10n.tr("留空使用预设"), text: $videoMaximumSizeText)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: .infinity)
                                    .onAppear {
                                        videoMaximumSizeText = settings.videoMaximumSizeMB.map(String.init) ?? ""
                                    }
                                    .onChange(of: videoMaximumSizeText) { value in
                                        let digits = String(value.filter(\.isNumber).prefix(4))
                                        if digits != value {
                                            videoMaximumSizeText = digits
                                            return
                                        }
                                        guard let requestedSize = Int(digits) else {
                                            settings.setVideoMaximumSizeMB(nil)
                                            return
                                        }
                                        let boundedSize = min(requestedSize, 5_000)
                                        if boundedSize != requestedSize {
                                            videoMaximumSizeText = String(boundedSize)
                                        }
                                        settings.setVideoMaximumSizeMB(boundedSize)
                                    }
                                    .onChange(of: settings.videoMaximumSizeMB) { value in
                                        let storedValue = value.map(String.init) ?? ""
                                        if storedValue != videoMaximumSizeText {
                                            videoMaximumSizeText = storedValue
                                        }
                                    }
                                Text("MB")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text(L10n.tr("关闭保留音频将自动剥离音频音轨，录屏体积可减小 30%–60% 并彻底消除环境杂音。"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }

    }

    private var presetsAndProfilesCard: some View {
        settingsCard(title: L10n.tr("平台一键预设与方案"), icon: "slider.horizontal.3") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("一键应用符合各主流工作流的硬指标参数配置："))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), alignment: .leading, spacing: 6) {
                            ForEach(CompressionScenario.allCases) { scenario in
                                let isRecentlyApplied = recentlyAppliedScenario == scenario
                                Button {
                                    model.applyCompressionScenario(scenario)
                                    withAnimation(DesignTokens.quickSpring) {
                                        recentlyAppliedScenario = scenario
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                        if recentlyAppliedScenario == scenario {
                                            withAnimation(DesignTokens.quickSpring) {
                                                recentlyAppliedScenario = nil
                                            }
                                        }
                                    }
                                } label: {
                                    Text(scenario.requiredProFeature == nil ? L10n.tr(scenario.title) : "\(L10n.tr(scenario.title)) · Pro")
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .buttonStyle(.softSurface(
                                    prominent: isRecentlyApplied,
                                    tint: isRecentlyApplied ? DesignTokens.emerald : .accentColor,
                                    size: .small,
                                    fullWidth: true
                                ))
                                .help(L10n.tr(scenario.detail))
                            }
                        }

                        HStack(spacing: 8) {
                            TextField(L10n.tr("方案名称（例如：微信公众号图）"), text: $newProfileName)
                                .textFieldStyle(.roundedBorder)
                            Button(L10n.tr("保存当前配置")) {
                                guard settings.saveCurrentProfile(name: newProfileName) != nil else { return }
                                newProfileName = ""
                            }
                            .buttonStyle(.softSurface(size: .small))
                            .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !settings.savedProfiles.isEmpty {
                            VStack(spacing: 4) {
                                ForEach(settings.savedProfiles) { profile in
                                    HStack {
                                        Text(profile.name)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        Spacer()
                                        Button(L10n.tr("应用")) { model.applySavedProfile(profile) }
                                            .buttonStyle(.softSurface(size: .mini))
                                        Button {
                                            settings.deleteProfile(profile.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 10))
                                        }
                                        .buttonStyle(.iconCircle(size: 22, destructive: true))
                                        .help(L10n.tr("删除此配置"))
                                        .accessibilityLabel(L10n.tr("删除此配置"))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.5)
                                    )
                                }
                            }
                            .animation(DesignTokens.smoothSpring, value: settings.savedProfiles.count)
                        }
                    }
                }

    }

    private var imageAndGifCard: some View {
        settingsCard(title: L10n.tr("图片与动图压缩"), icon: "photo.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(L10n.tr("文件输出格式"), selection: Binding(
                            get: { settings.imageFileOutputFormat },
                            set: { model.setImageFileOutputFormat($0) }
                        )) {
                            ForEach(ImageFileOutputFormat.allCases) { format in
                                Text(L10n.tr(format.title))
                                    .tag(format)
                                    .disabled(format.typeIdentifier.map { !ImageCompressor.encodingAvailable(for: $0) } ?? false)
                            }
                        }

                        Picker(L10n.tr("最长边分辨率上限"), selection: Binding(
                            get: { settings.imageResizePreset },
                            set: { settings.setImageResizePreset($0) }
                        )) {
                            ForEach(ImageResizePreset.allCases) { preset in
                                Text(L10n.tr(preset.title)).tag(preset)
                            }
                        }

                        Picker(L10n.tr("PNG 压缩模式"), selection: Binding(
                            get: { settings.pngOptimizationMode },
                            set: { settings.setPNGOptimizationMode($0) }
                        )) {
                            ForEach(PNGOptimizationMode.allCases) { mode in
                                Text(L10n.tr(mode.title)).tag(mode)
                            }
                        }

                        Text(L10n.tr("智能压缩采用感知调色板量化，可大幅缩减 PNG 体积并完整保留半透明；高画质与归档场景默认无损。"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)

                        HStack(spacing: 10) {
                            Text(L10n.tr("有损压缩画质"))
                                .font(.system(size: 11))
                            Slider(value: Binding(
                                get: { settings.imageQuality },
                                set: { settings.setImageQuality($0) }
                            ), in: 0.4...0.96, step: 0.04)
                            Text("\(Int(settings.imageQuality * 100))%")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .frame(width: 36, alignment: .trailing)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L10n.tr("图片体积上限"))
                                .font(.system(size: 11))
                            HStack(spacing: 8) {
                                TextField(L10n.tr("留空关闭"), text: $imageMaximumSizeText)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(maxWidth: .infinity)
                                    .focused($isImageMaxSizeFocused)
                                    .onAppear {
                                        imageMaximumSizeText = settings.imageMaximumSizeMB.map { String(format: "%g", $0) } ?? ""
                                    }
                                    .onChange(of: imageMaximumSizeText) { value in
                                        var seenDot = false
                                        let filtered = String(value.filter { ch in
                                            if ch == "." {
                                                guard !seenDot else { return false }
                                                seenDot = true
                                                return true
                                            }
                                            return ch.isNumber
                                        }.prefix(7))
                                        if filtered != value {
                                            imageMaximumSizeText = filtered
                                        }
                                    }
                                    .onSubmit { commitImageMaximumSize() }
                                    .onChange(of: isImageMaxSizeFocused) { focused in
                                        if !focused { commitImageMaximumSize() }
                                    }
                                    .onChange(of: settings.imageMaximumSizeMB) { value in
                                        guard !isImageMaxSizeFocused else { return }
                                        let storedValue = value.map { String(format: "%g", $0) } ?? ""
                                        if storedValue != imageMaximumSizeText {
                                            imageMaximumSizeText = storedValue
                                        }
                                    }
                                Text("MB")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Toggle(L10n.tr("移除 EXIF、GPS 拍摄地点与隐私元数据"), isOn: Binding(
                            get: { settings.stripImageMetadata },
                            set: { settings.setStripImageMetadata($0) }
                        ))

                        Text(L10n.tr("设置体积上限后，DropSqueeze 会尽量以最高画质达标；动图仍保持 GIF 格式。剪贴板图片也使用此上限。"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }

    }

    private var automationRecipesCard: some View {
        settingsCard(title: L10n.tr("自动化流程配方"), icon: "arrow.triangle.2.circlepath") {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(L10n.tr("把监控范围、压缩配置、文件筛选和输出命名保存成可复用配方；在其他监控目录中套用后，保存目录规则即可开始自动处理。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        if settings.automationRecipes.isEmpty {
                            Text(L10n.tr("配方会从监控目录规则中创建。添加一个目录并配置规则后，选择「保存为流程配方」。"))
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        } else {
                            ForEach(settings.automationRecipes) { recipe in
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: recipe.isAvailable(savedProfiles: settings.savedProfiles)
                                          ? "arrow.triangle.2.circlepath"
                                          : "exclamationmark.triangle.fill")
                                        .foregroundStyle(recipe.isAvailable(savedProfiles: settings.savedProfiles)
                                                         ? Color.accentColor
                                                         : Color.orange)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(recipe.name)
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text(recipe.summary(savedProfiles: settings.savedProfiles))
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 2)
                                    Button {
                                        settings.deleteAutomationRecipe(recipe.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10))
                                    }
                                    .buttonStyle(.iconCircle(size: 22, destructive: true))
                                    .help(L10n.tr("删除流程配方"))
                                    .accessibilityLabel(L10n.tr("删除流程配方"))
                                }
                                .padding(.vertical, 4)
                                if recipe.id != settings.automationRecipes.last?.id {
                                    Divider().opacity(0.3)
                                }
                            }
                            Text(L10n.tr("最多保存 %d 个配方。删除配方不会移除已保存到目录的规则。", RulesSettings.maximumAutomationRecipeCount))
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .animation(DesignTokens.smoothSpring, value: settings.automationRecipes.count)
                }

    }

    private var monitoredFoldersCard: some View {
        settingsCard(title: L10n.tr("文件夹实时自动监控"), icon: "folder.badge.gearshape") {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.monitoredFolders.isEmpty {
                            Text(L10n.tr("尚未添加监控文件夹。可将系统的「截屏」或「录屏」存放目录加入监控。"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }

                        ForEach(model.monitoredFolders) { folder in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Image(systemName: model.isFolderWatching(folder) ? "folder.badge.gearshape" : "folder")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(folder.displayName)
                                            .font(.system(size: 11, weight: .semibold))
                                            .lineLimit(1)
                                        Text(folder.path)
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Button {
                                        model.removeWatchedFolder(folder)
                                    } label: {
                                        Image(systemName: "minus")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    .buttonStyle(.iconCircle(size: 22, destructive: true))
                                    .help(L10n.tr("移除此监控文件夹"))
                                    .accessibilityLabel(L10n.tr("移除此监控文件夹"))
                                }

                                FolderRuleEditor(model: model, folder: folder)

                                if folder.id != model.monitoredFolders.last?.id {
                                    Divider().opacity(0.3)
                                }
                            }
                        }

                        HStack {
                            Button {
                                model.chooseWatchedFolder()
                            } label: {
                                Label(L10n.tr("添加监控目录"), systemImage: "plus")
                            }
                            .buttonStyle(.softSurface(size: .small))

                            Spacer()

                            if !model.monitoredFolders.isEmpty {
                                StatusBadge(
                                    title: model.isWatchingFolder ? L10n.tr("监控中") : L10n.tr("已暂停"),
                                    color: model.isWatchingFolder ? DesignTokens.emerald : .secondary,
                                    isSubtle: true
                                )
                            }
                        }

                        if !purchaseManager.isPro && !model.monitoredFolders.isEmpty {
                            Text(L10n.tr("免费版可监控 1 个文件夹；添加更多目录需要 Pro 权限。"))
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .animation(DesignTokens.smoothSpring, value: model.monitoredFolders.count)
                }

    }

    private var pdfAndProRulesCard: some View {
        settingsCard(title: L10n.tr("PDF 与 Pro 高级规则"), icon: "sparkles") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("Pro 可智能重采样优化 PDF 内嵌位图，保留全部矢量文本与表格结构。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        if !purchaseManager.isPro {
                            Button(L10n.tr("解锁 PDF 高级压缩")) { model.requestPro(for: .pdfCompression) }
                                .buttonStyle(.softSurface(prominent: true, size: .small))
                        }

                        Divider().opacity(0.3)

                        ForEach(ProFeature.allCases.filter { $0 != .fileWebPOutput }) { feature in
                            Toggle(isOn: Binding(
                                get: { settings.isEnabled(feature) },
                                set: { model.setProFeature(feature, enabled: $0) }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.tr(feature.title))
                                        .font(.system(size: 11, weight: .medium))
                                    Text(L10n.tr(feature.detail))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .disabled(
                                (feature == .clipboardWebPOutput || feature == .fileWebPOutput)
                                    && !ImageCompressor.webPEncodingAvailable
                            )
                        }
                    }
                }

    }

    private var shortcutsCard: some View {
        settingsCard(title: L10n.tr("快捷指令与 Finder 联动"), icon: "command") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("在 macOS「快捷指令」中可直接调用“压缩媒体文件”动作；在 Finder 中右键快速操作亦可一键调用。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        Divider().opacity(0.3)

                        Text(L10n.tr("命令行 CLI（支持 --max-mb / --webp / --mute）"))
                            .font(.system(size: 10.5, weight: .semibold))

                        Button(L10n.tr("复制 CLI 命令")) {
                            let executable = Bundle.main.executableURL?.path ?? "/Applications/DropSqueeze.app/Contents/MacOS/DropSqueeze"
                            let command = "\"\(executable)\" compress --max-mb 10 "
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(command, forType: .string)
                        }
                        .buttonStyle(.softSurface(size: .small))
                    }
                }

    }

    private var privacyCard: some View {
        settingsCard(title: L10n.tr("隐私安全与数据保护"), icon: "lock.shield.fill") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("所有媒体运算 100% 在 Mac 本地完成；绝不上传任何图片、视频或剪贴板隐私。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Button(L10n.tr("查看隐私声明")) { model.requestPrivacyPolicy() }
                                .buttonStyle(.softSurface(size: .small))

                            Button(L10n.tr("开源许可")) { showingOpenSourceLicenses = true }
                                .buttonStyle(.softSurface(size: .small))

                            Spacer()

                            Button(L10n.tr("清空本地历史记录")) { model.clearHistory() }
                                .buttonStyle(.softSurface(size: .small, destructive: true))
                        }
                    }
                }
    }

    // MARK: - Pro Status Header

    private var proStatusHeader: some View {
        HStack(spacing: 11) {
            AppBrandIcon(size: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(purchaseManager.isPro ? L10n.tr("DropSqueeze Pro 已激活") : L10n.tr("DropSqueeze 免费版"))
                        .font(.system(size: 13, weight: .bold))
                    if purchaseManager.isPro {
                        StatusBadge(title: "PRO", color: .accentColor)
                    }
                }
                Text(purchaseManager.isPro ? L10n.tr("享有无限自动处理、PDF 重采样、多目录监控与全量高级规则") : L10n.tr("每日免费额度：图片 15 张 · 视频 3 个 · 单目录监控"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !purchaseManager.isPro {
                Button(L10n.tr("升级 Pro")) { model.requestPro(for: .general) }
                    .buttonStyle(.softSurface(prominent: true, size: .small))
            }
        }
        .padding(12)
        .background(
            purchaseManager.isPro
                ? Color.accentColor.opacity(0.08)
                : DesignTokens.cardFill,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    purchaseManager.isPro ? Color.accentColor.opacity(0.25) : DesignTokens.cardBorder,
                    lineWidth: 1
                )
        )
    }

    // MARK: - Reusable Settings Card Container

    @ViewBuilder
    private func settingsCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 20, height: 20)
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text(title)
                    .font(.system(size: 12, weight: .bold))
            }

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 1)
        )
    }
    private func commitImageMaximumSize() {
        guard !imageMaximumSizeText.isEmpty else {
            settings.setImageMaximumSizeMB(nil)
            return
        }
        guard let requested = Double(imageMaximumSizeText), requested.isFinite else {
            imageMaximumSizeText = settings.imageMaximumSizeMB.map { String(format: "%g", $0) } ?? ""
            return
        }
        let bounded = min(max(requested, ImageOutputSizeLimit.minimumMegabytes), ImageOutputSizeLimit.maximumMegabytes)
        settings.setImageMaximumSizeMB(bounded)
        imageMaximumSizeText = String(format: "%g", bounded)
    }
}

struct FolderRuleEditor: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings: RulesSettings
    let folder: MonitoredFolder
    @State private var rule: FolderWatchRule
    @State private var maximumSizeText: String
    @State private var automationRecipeName = ""
    @State private var automationRecipeFeedback: String?
    @State private var automationRecipeFeedbackIsSuccess = false
    @State private var isExpanded: Bool
    @State private var justSavedRule = false

    init(model: AppModel, folder: MonitoredFolder, initiallyExpanded: Bool = false) {
        self.model = model
        self._settings = ObservedObject(wrappedValue: model.settings)
        self.folder = folder
        _rule = State(initialValue: folder.rule)
        _maximumSizeText = State(initialValue: folder.rule.maximumFileSizeMB.map(String.init) ?? "")
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(L10n.tr("监控规则配置 · %@", L10n.tr(folder.rule.scope.title)), isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                if !settings.automationRecipes.isEmpty {
                    Menu {
                        ForEach(settings.automationRecipes) { recipe in
                            Button {
                                guard recipe.isAvailable(savedProfiles: settings.savedProfiles) else {
                                    automationRecipeFeedbackIsSuccess = false
                                    automationRecipeFeedback = L10n.tr("此配方使用的压缩配置已删除，请先选择可用配置。")
                                    return
                                }
                                rule = recipe.rule
                                automationRecipeFeedbackIsSuccess = true
                                maximumSizeText = recipe.rule.maximumFileSizeMB.map(String.init) ?? ""
                                automationRecipeFeedback = L10n.tr("已套用「%@」；保存目录规则后生效。", recipe.name)
                            } label: {
                                Text(recipe.isAvailable(savedProfiles: settings.savedProfiles)
                                     ? recipe.name
                                     : L10n.tr("%@ · 配置已删除", recipe.name))
                            }
                            .disabled(!recipe.isAvailable(savedProfiles: settings.savedProfiles))
                        }
                    } label: {
                        Label(L10n.tr("套用流程配方"), systemImage: "arrow.down.doc")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(DesignTokens.controlFill, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
                            )
                    }
                    .menuStyle(.borderlessButton)
                }

                Picker(L10n.tr("压缩配置"), selection: $rule.compressionProfileIdentifier) {
                    if !rule.usesCurrentCompressionProfile,
                       rule.resolvedCompressionProfile(savedProfiles: settings.savedProfiles) == nil {
                        Text(L10n.tr("已删除的配置")).tag(rule.compressionProfileIdentifier)
                    }
                    Text(L10n.tr("使用当前设置")).tag(CompressionProfileReference.currentIdentifier)
                    ForEach(CompressionScenario.allCases) { scenario in
                        let identifier = CompressionProfileReference.identifier(for: scenario)
                        Text(scenario.requiredProFeature == nil ? L10n.tr(scenario.title) : "\(L10n.tr(scenario.title)) · Pro")
                            .tag(identifier)
                    }
                    if !settings.savedProfiles.isEmpty {
                        Divider()
                        ForEach(settings.savedProfiles) { profile in
                            Text(profile.name)
                                .tag(CompressionProfileReference.identifier(for: profile))
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("处理文件类型"))
                        .font(.system(size: 11))
                    Picker("", selection: $rule.scope) {
                        ForEach(FolderWatchScope.allCases) { scope in
                            Text(L10n.tr(scope.title)).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Toggle(L10n.tr("包含子文件夹 (递归监控)"), isOn: $rule.includeSubfolders)
                TextField(L10n.tr("文件名必须包含（可留空）"), text: $rule.filenameContains)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Text(L10n.tr("最大文件大小"))
                    TextField(L10n.tr("不限"), text: $maximumSizeText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                        .onChange(of: maximumSizeText) { value in
                            let digits = String(value.filter(\.isNumber).prefix(7))
                            if digits != value { maximumSizeText = digits }
                        }
                    Text("MB")
                }

                TextField(L10n.tr("输出命名模板：{name}-compressed"), text: $rule.outputNameTemplate)
                    .textFieldStyle(.roundedBorder)
                Text(L10n.tr("可用变量：{name} 原文件名，{date} 当前日期。原文件始终保留。"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)

                HStack(spacing: 6) {
                    TextField(L10n.tr("新配方名称"), text: $automationRecipeName)
                        .textFieldStyle(.roundedBorder)
                    Button(L10n.tr("保存为配方")) { saveAutomationRecipe() }
                        .buttonStyle(.softSurface(size: .small))
                        .disabled(automationRecipeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let automationRecipeFeedback {
                    Text(automationRecipeFeedback)
                        .font(.system(size: 9.5))
                        .foregroundStyle(automationRecipeFeedbackIsSuccess ? DesignTokens.emerald : .orange)
                        .transition(.opacity)
                }

                HStack {
                    Spacer()
                    Button(L10n.tr("保存此目录规则")) {
                        model.updateFolderRule(folder.id, rule: currentRuleForSaving())
                        withAnimation(DesignTokens.quickSpring) {
                            justSavedRule = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            withAnimation(DesignTokens.quickSpring) {
                                justSavedRule = false
                            }
                        }
                    }
                    .buttonStyle(.softSurface(
                        prominent: true,
                        tint: justSavedRule ? DesignTokens.emerald : .accentColor,
                        size: .small
                    ))
                }
            }
            .padding(.top, 6)
            .animation(DesignTokens.quickSpring, value: automationRecipeFeedback)
        }
        .font(.system(size: 11))
    }

    private func currentRuleForSaving() -> FolderWatchRule {
        var savedRule = rule
        savedRule.maximumFileSizeMB = Int(maximumSizeText).flatMap { $0 > 0 ? $0 : nil }
        if savedRule.outputNameTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            savedRule.outputNameTemplate = "{name}-compressed"
        }
        return savedRule
    }

    private func saveAutomationRecipe() {
        guard let recipe = settings.saveAutomationRecipe(
            name: automationRecipeName,
            rule: currentRuleForSaving()
        ) else {
            automationRecipeFeedbackIsSuccess = false
            automationRecipeFeedback = L10n.tr("无法保存：名称最多 40 字、筛选词最多 80 字、模板最多 120 字；检查压缩配置，配方上限为 %d 个。", RulesSettings.maximumAutomationRecipeCount)
            return
        }
        automationRecipeName = ""
        automationRecipeFeedbackIsSuccess = true
        automationRecipeFeedback = L10n.tr("已保存流程配方「%@」", recipe.name)
    }
}

@MainActor
final class PrivacyPolicyWindowController: NSObject {
    private let window: NSWindow

    override init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        self.window = window
        super.init()
        window.title = L10n.tr("隐私安全说明")
        window.isReleasedWhenClosed = false
        let hostingController = NSHostingController(
            rootView: PrivacyPolicyView(onClose: { [weak window] in window?.close() })
        )
        hostingController.sizingOptions = [.intrinsicContentSize]
        window.contentViewController = hostingController
        window.center()
    }

    func show() {
        window.title = L10n.tr("隐私安全说明")
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss
    var onClose: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 24, height: 24)
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(L10n.tr("隐私安全说明"))
                        .font(.system(size: 16, weight: .bold))
                }
                Spacer()
                Button(L10n.tr("完成")) {
                    if let onClose { onClose() } else { dismiss() }
                }
                    .buttonStyle(.softSurface(prominent: true, size: .regular))
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    policySection(icon: "cpu", "100% Mac 本地运算", "所有图片有损/无损压缩、视频硬件编码、Vision 端侧 OCR 提取及剪贴板处理全部在您的 Mac 本机完成，不会向开发者或任何第三方服务器上传任何字节。")
                    policySection(icon: "doc.on.clipboard", "剪贴板保护", "启用剪贴板监控后，仅在检测到新复制的图片或媒体 URL 时生成更小副本并置回剪贴板；应用通过内部私有标记防止循环触发。")
                    policySection(icon: "folder.badge.person.crop", "沙盒安全与书签授权", "选择的监控文件夹及输出目录仅在本机通过 App Sandbox 安全作用域书签持久化，您可随时在设置中暂停监控或移除文件夹。")
                    policySection(icon: "checkmark.shield", "购买与权限", "应用内购买通过 Apple StoreKit 2 官方系统框架验证，DropSqueeze 不收集任何支付卡号或 Apple ID 凭证。")

                    Text(L10n.tr("隐私协议版本：2026 年 10 月 · 纯端侧零云端架构"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(width: 460, height: 440)
    }

    private func policySection(icon: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 24, height: 24)
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.tr(title))
                    .font(.system(size: 12, weight: .bold))
                Text(L10n.tr(body))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }
}

struct OpenSourceLicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private struct LicenseEntry: Identifiable {
        let id = UUID()
        let name: String
        let license: String
        let notice: String
    }

    private let entries: [LicenseEntry] = [
        LicenseEntry(
            name: "libimgquant",
            license: "BSD-2-Clause",
            notice: "Perceptual OKLab PNG palette quantization library. Copyright (c) libimgquant contributors. Licensed under the BSD 2-Clause License."
        ),
        LicenseEntry(
            name: "oxipng",
            license: "MIT",
            notice: "Multithreaded lossless PNG optimizer. Copyright (c) Joshua Holmer and oxipng contributors. Licensed under the MIT License."
        ),
        LicenseEntry(
            name: "MozJPEG (mozjpeg-sys)",
            license: "BSD-3-Clause / IJG / Zlib",
            notice: "Mozilla JPEG encoder based on libjpeg-turbo and Independent JPEG Group libjpeg. Licensed under the BSD 3-Clause, IJG, and zlib licenses."
        ),
        LicenseEntry(
            name: "libwebp",
            license: "BSD-3-Clause",
            notice: "WebP image codec library. Copyright (c) Google Inc. Licensed under the BSD 3-Clause License."
        ),
        LicenseEntry(
            name: "zlib",
            license: "Zlib",
            notice: "Compression library. Copyright (c) Jean-loup Gailly and Mark Adler. Licensed under the zlib License."
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("开源许可"))
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }
                    .buttonStyle(.softSurface(prominent: true, size: .regular))
                    .keyboardShortcut(.cancelAction)
            }

            Text(L10n.tr("DropSqueeze 本地图像引擎完全离线运行，使用以下商业友好的宽松开源组件："))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(entry.name)
                                    .font(.system(size: 12, weight: .bold))
                                Spacer()
                                Text(entry.license)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.notice)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
                        )
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 460, height: 420)
    }
}
