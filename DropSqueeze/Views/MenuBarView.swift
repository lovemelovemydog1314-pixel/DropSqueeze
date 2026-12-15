import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var purchaseManager: PurchaseManager
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab = 0

    init(model: AppModel) {
        self.model = model
        self._purchaseManager = ObservedObject(wrappedValue: model.purchaseManager)
    }

    private var tabItems: [MatchedTabItem] {
        [
            MatchedTabItem(tag: 0, title: L10n.tr("概览"), icon: "square.grid.2x2"),
            MatchedTabItem(tag: 1, title: L10n.tr("设置"), icon: "gearshape")
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header Bar
            headerSection
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)

            // Matched-Geometry Segmented Tab Bar
            MatchedTabBar(items: tabItems, selection: $selectedTab)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            Rectangle()
                .fill(DesignTokens.subtleDivider)
                .frame(height: 0.75)

            // Content Area
            Group {
                if selectedTab == 0 {
                    overviewContent
                        .transition(.opacity)
                } else {
                    SettingsView(model: model, settings: model.settings, purchaseManager: model.purchaseManager)
                        .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: selectedTab)

            Rectangle()
                .fill(DesignTokens.subtleDivider)
                .frame(height: 0.75)

            footerSection
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .frame(width: 380, height: 530)
    }

    // MARK: - Header Section

    private var headerSection: some View {
        HStack(spacing: 10) {
            AppBrandIcon(size: 30)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("DropSqueeze")
                        .font(.system(size: 14, weight: .bold))
                    if purchaseManager.isPro {
                        StatusBadge(title: "PRO", systemImage: "sparkles", color: .accentColor)
                    }
                }
                Text(purchaseManager.isPro ? L10n.tr("极速静默媒体压缩") : L10n.tr("每日免费额度生效中"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !purchaseManager.isPro {
                Button {
                    model.requestPro(for: .general)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.tr("升级 Pro"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        LinearGradient(
                            colors: [Color.accentColor, Color(red: 0.10, green: 0.44, blue: 0.95)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.3), lineWidth: 0.75)
                    )
                    .foregroundStyle(.white)
                    .shadow(color: Color.accentColor.opacity(0.3), radius: 3, y: 1)
                }
                .buttonStyle(.tactile)
            }
        }
    }

    // MARK: - Overview Content

    private var overviewContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Live Status / Ongoing Task Card
                Group {
                    if model.isProcessing || model.currentFileName != nil {
                        activeProcessingCard
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    } else {
                        idleStatusCard
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
                .animation(reduceMotion ? nil : DesignTokens.smoothSpring, value: model.isProcessing || model.currentFileName != nil)

                // Metric Hero Stats
                metricDashboard

                // Floating Notch / Drop Zone & Quick Actions
                quickActionControls

                quickStatusStrip

                clipboardCollectionSection

                // Monitored Folder Status
                watchedFolderCard

                // Batch Queue (if any)
                if !model.queueJobs.isEmpty {
                    queueSection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Recent Compression History
                if !model.history.isEmpty {
                    recentHistorySection
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .animation(reduceMotion ? nil : DesignTokens.smoothSpring, value: model.queueJobs.count)
            .animation(reduceMotion ? nil : DesignTokens.smoothSpring, value: model.history.first?.id)
        }
    }

    // MARK: - Active Processing Card

    private var activeProcessingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.tr("正在静默压缩…"))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let progress = model.currentProgress {
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.accentColor)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(DesignTokens.quickSpring, value: Int(progress * 100))
                }
            }

            if let currentFileName = model.currentFileName {
                Text(currentFileName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let progress = model.currentProgress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .animation(DesignTokens.quickSpring, value: progress)
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
        )
    }

    // MARK: - Idle Status Card

    private var idleStatusCard: some View {
        HStack(spacing: 6) {
            LivePulseDot(size: 6.5, color: DesignTokens.emerald, isActive: true)

            Text(model.statusMessage)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Spacer()

            if model.canUndoClipboardCompression {
                Button(L10n.tr("撤销剪贴板")) {
                    model.undoClipboardCompression()
                }
                .buttonStyle(.softSurface(tint: .accentColor, size: .mini))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }

    // MARK: - Metric Dashboard

    private var metricDashboard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                MetricCounterCard(
                    title: L10n.tr("今日已压缩"),
                    value: model.todayCompressionCount == 1 ? L10n.tr("1 项") : L10n.tr("%d 项", model.todayCompressionCount),
                    subtitle: model.purchaseManager.isPro
                        ? L10n.tr("无限处理")
                        : (model.automaticImageCountToday >= AutomaticUsageKind.image.dailyLimit
                            ? L10n.tr("今日免费图片额度已用完")
                            : (model.automaticVideoCountToday >= AutomaticUsageKind.video.dailyLimit
                                ? L10n.tr("今日免费视频额度已用完")
                                : L10n.tr("剩余充足"))),
                    icon: "arrow.down.circle"
                )

                MetricCounterCard(
                    title: L10n.tr("累计节省空间"),
                    value: model.formattedSize(model.totalSavedBytes),
                    subtitle: L10n.tr("本周省 %@", model.formattedSize(model.weeklySavedBytes)),
                    icon: "sparkles",
                    tintColor: .accentColor
                )
            }

            // Achievement Report Action & Free Quota info
            HStack(spacing: 8) {
                if !model.purchaseManager.isPro {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("自动额度：图 %d/15 · 视 %d/3", model.automaticImageCountToday, model.automaticVideoCountToday))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            quotaGauge(
                                used: model.automaticImageCountToday,
                                limit: AutomaticUsageKind.image.dailyLimit
                            )
                            quotaGauge(
                                used: model.automaticVideoCountToday,
                                limit: AutomaticUsageKind.video.dailyLimit
                            )
                            .frame(maxWidth: 44)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    model.requestSavingsCard()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.tr("成就战报"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.75)
                    )
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.tactile)
                .help(L10n.tr("查看并导出可视化省流成就卡片"))
            }
        }
    }

    private func quotaGauge(used: Int, limit: Int) -> some View {
        let ratio = limit > 0 ? min(1.0, max(0.0, Double(used) / Double(limit))) : 0.0
        let barColor: Color = ratio >= 0.99 ? .orange : (ratio >= 0.75 ? .yellow : .accentColor)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DesignTokens.controlFill)
                Capsule()
                    .fill(barColor.opacity(0.85))
                    .frame(width: max(ratio > 0 ? 4 : 0, proxy.size.width * ratio))
            }
        }
        .frame(height: 3.5)
        .animation(DesignTokens.smoothSpring, value: used)
    }

    // MARK: - Quick Action Controls

    private var quickActionControls: some View {
        let dropZoneShortcut = model.settings.toggleDropZoneShortcut?.displayString
        // Stack the two primary actions vertically so longer localized titles
        // (e.g. German, French, Japanese) never compete for half of the popover width.
        return VStack(spacing: 6) {
            // DropZone toggle button
            Button {
                withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                    model.toggleDropZone()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.isDropZoneVisible ? "eye.slash.fill" : "hand.draw.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(model.isDropZoneVisible ? Color.accentColor : Color.secondary)
                    Text(model.isDropZoneVisible ? L10n.tr("收起压缩舱") : L10n.tr("唤出压缩舱"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    if let dropZoneShortcut, model.settings.globalHotkeysEnabled {
                        Text(dropZoneShortcut)
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(DesignTokens.controlFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    } else {
                        Circle()
                            .fill(model.isDropZoneVisible ? Color.accentColor : Color.secondary.opacity(0.4))
                            .frame(width: 6, height: 6)
                            .scaleEffect(model.isDropZoneVisible ? 1.15 : 1.0)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .interactiveCard(cornerRadius: 8, isSelected: model.isDropZoneVisible)
            }
            .buttonStyle(.tactile)

            Button {
                model.requestVideoQuickEdit()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "scissors")
                        .font(.system(size: 11))
                    Text(L10n.tr("视频轻编辑"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .interactiveCard(cornerRadius: 8, isSelected: true)
            }
            .buttonStyle(.tactile)
            .help(L10n.tr("剪辑片段、导出 GIF 或提取音频"))
        }
    }

    private var quickStatusStrip: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach([CompressionScenario.balanced, .messaging, .highQuality, .weChat, .emailAttachment, .webPublishing, .silentTutorial, .archive]) { scenario in
                    Button {
                        model.applyCompressionScenario(scenario)
                    } label: {
                        HStack {
                            Text(scenario.requiredProFeature == nil ? L10n.tr(scenario.title) : "\(L10n.tr(scenario.title)) · Pro")
                            if model.settings.activeScenario == scenario {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(model.settings.activeScenarioDisplayTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)

            Spacer()

            Button {
                withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                    model.settings.setReplaceOriginalByDefault(!model.settings.replaceOriginalByDefault)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.settings.replaceOriginalByDefault ? "arrow.triangle.2.circlepath" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(model.settings.replaceOriginalByDefault ? L10n.tr("替换原文件") : L10n.tr("保留副本"))
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(model.settings.replaceOriginalByDefault ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("点击切换默认输出方式"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }

    private var clipboardCollectionSection: some View {
        let isExpanded = model.settings.clipboardCollectionEnabled || !model.clipboardCollectionItems.isEmpty
        return VStack(alignment: .leading, spacing: isExpanded ? 8 : 0) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(model.settings.clipboardCollectionEnabled ? Color.accentColor : Color.secondary)
                Text(L10n.tr("剪贴板收集栏"))
                    .font(.system(size: 11, weight: .semibold))
                if !model.clipboardCollectionItems.isEmpty {
                    Text("\(model.clipboardCollectionItems.count)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(DesignTokens.controlFill, in: Capsule())
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.settings.clipboardCollectionEnabled },
                    set: { model.setClipboardCollectionEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .fixedSize()
            }

            if model.settings.clipboardCollectionEnabled && model.clipboardCollectionItems.isEmpty {
                Text(L10n.tr("开启后，复制图片或 Finder 文件即可加入"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            } else if !model.clipboardCollectionItems.isEmpty {
                HStack {
                    Text("\(model.clipboardCollectionItems.count) / \(ClipboardCollectionBuffer.maximumItemCount) \(L10n.tr("items_unit"))")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("清空")) { model.clearClipboardCollection() }
                        .buttonStyle(.softSurface(size: .mini, destructive: true))
                }

                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(model.clipboardCollectionItems) { item in
                            ClipboardCollectionItemCard(
                                item: item,
                                onCopy: { model.copyClipboardCollectionItem(item) },
                                onRemove: { model.removeClipboardCollectionItem(item) }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .frame(height: 132)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isExpanded ? 9 : 7)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
        .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isExpanded)
    }

    // MARK: - Watched Folder Card

    private var watchedFolderCard: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(model.isWatchingFolder ? Color.accentColor.opacity(0.14) : DesignTokens.controlFill)
                    .frame(width: 26, height: 26)
                Image(systemName: model.isWatchingFolder ? "folder.badge.gearshape" : "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(model.isWatchingFolder ? Color.accentColor : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(model.isWatchingFolder ? L10n.tr("文件夹自动监控中") : L10n.tr("文件夹监控已暂停"))
                    .font(.system(size: 11, weight: .semibold))
                if let path = model.watchedFolderPath {
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(L10n.tr("在设置中选择自动监控的截图文件夹"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)

            Button(L10n.tr("配置")) {
                withAnimation(DesignTokens.quickSpring) {
                    selectedTab = 1
                }
            }
            .buttonStyle(.softSurface(size: .mini))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .interactiveCard(cornerRadius: 8)
    }

    // MARK: - Batch Queue Section

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.tr("批处理队列 · %d 待处理", model.queueJobs.filter { $0.state == .queued || $0.state == .processing }.count))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isManualQueueRunning {
                    Button(model.isManualQueuePaused ? L10n.tr("继续") : L10n.tr("暂停")) {
                        model.isManualQueuePaused ? model.resumeManualQueue() : model.pauseManualQueue()
                    }
                    .buttonStyle(.softSurface(size: .mini))

                    Button(L10n.tr("停止")) { model.stopManualQueue() }
                        .buttonStyle(.softSurface(size: .mini, destructive: true))
                } else {
                    Button(L10n.tr("清空")) { model.clearFinishedQueueJobs() }
                        .buttonStyle(.softSurface(size: .mini, destructive: true))
                }
            }

            VStack(spacing: 4) {
                ForEach(model.queueJobs) { job in
                    HStack(spacing: 6) {
                        if job.state == .processing {
                            if let progress = job.progress {
                                ProgressView(value: progress).frame(width: 32)
                            } else {
                                ProgressView().controlSize(.mini)
                            }
                        } else {
                            Image(systemName: job.state == .completed ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 10))
                                .foregroundStyle(job.state == .completed ? DesignTokens.emerald : Color.secondary)
                        }
                        Text(job.url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(L10n.tr(job.state.title))
                            .foregroundStyle(.secondary)
                            .help(job.localizedDetail?() ?? L10n.tr(job.detail ?? ""))
                        Menu {
                            Button(L10n.tr("使用当前设置")) {
                                model.setQueueJobProfile(job.id, identifier: CompressionProfileReference.currentIdentifier)
                            }
                            Divider()
                            ForEach(CompressionScenario.allCases) { scenario in
                                Button(L10n.tr(scenario.title)) {
                                    model.setQueueJobProfile(
                                        job.id,
                                        identifier: CompressionProfileReference.identifier(for: scenario)
                                    )
                                }
                            }
                            if !model.settings.savedProfiles.isEmpty {
                                Divider()
                                ForEach(model.settings.savedProfiles) { profile in
                                    Button(profile.name) {
                                        model.setQueueJobProfile(
                                            job.id,
                                            identifier: CompressionProfileReference.identifier(for: profile)
                                        )
                                    }
                                }
                            }
                        } label: {
                            Label(job.profileOverride?.name ?? L10n.tr("当前设置"), systemImage: "slider.horizontal.3")
                                .font(.system(size: 9, weight: .medium))
                                .lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .disabled(job.state != .queued)
                        .help(job.state == .queued ? L10n.tr("为此文件选择单独的压缩配置") : L10n.tr("此文件使用：%@", job.profileOverride?.name ?? L10n.tr("当前设置")))
                        if job.state == .queued {
                            Button {
                                model.removeQueuedJob(job.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .buttonStyle(.iconCircle(size: 20, destructive: true))
                            .help(L10n.tr("从队列移除"))
                            .accessibilityLabel(L10n.tr("从队列移除"))
                        } else if job.state == .skipped || job.state == .cancelled {
                            Button {
                                model.retryQueueJob(job.id)
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .buttonStyle(.iconCircle(size: 20))
                            .help(L10n.tr("重试此文件"))
                            .accessibilityLabel(L10n.tr("重试此文件"))
                        }
                    }
                    .font(.system(size: 10))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .padding(8)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }

    // MARK: - Recent History Section

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tr("最近压缩"))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(L10n.tr("保留最近 10 项"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button(L10n.tr("清空")) {
                    model.clearHistory()
                }
                .buttonStyle(.softSurface(size: .mini, destructive: true))
                .help(L10n.tr("清空本地历史记录"))
            }

            VStack(spacing: 5) {
                ForEach(model.history.prefix(10)) { item in
                    historyRow(for: item)
                }
            }
        }
    }

    private func historyRow(for item: HistoryItem) -> some View {
        HStack(spacing: 8) {
            // Icon Badge
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(iconBackgroundColor(for: item.kind))
                    .frame(width: 22, height: 22)
                Image(systemName: icon(for: item.kind))
                    .font(.system(size: 10))
                    .foregroundStyle(iconForegroundColor(for: item.kind))
            }

            // Name
            VStack(alignment: .leading, spacing: 1) {
                Text(item.kind == .clipboardImage && item.name == "剪贴板图片" ? L10n.tr("剪贴板图片") : item.name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Text("\(model.formattedSize(item.originalBytes)) → \(model.formattedSize(item.resultBytes))")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            // Saved Badge
            if item.kind == .imageFile && item.resultBytes >= item.originalBytes {
                Text(L10n.tr("格式转换"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(DesignTokens.controlFill, in: Capsule())
            } else {
                Text("−\(model.formattedSize(item.savedBytes))")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.5)
                    )
            }

            // Quick Menu
            if item.outputPath != nil {
                Menu {
                    Button(L10n.tr("打开压缩结果")) { model.openOutput(for: item) }
                    Button(L10n.tr("在 Finder 中显示")) { model.revealOutput(for: item) }
                    if item.sourcePath != nil {
                        Button(L10n.tr("对比原件与结果")) { model.requestComparison(for: item) }
                    }
                    if item.kind == .imageFile {
                        Button(L10n.tr("识别并拷贝文字 (OCR)")) {
                            Task { await model.recognizeAndCopyText(for: item) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(DesignTokens.controlFill, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.5)
                        )
                }
                .menuStyle(.borderlessButton)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .interactiveCard(cornerRadius: 7)
    }

    // MARK: - Footer Section

    private var footerSection: some View {
        HStack {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.accentColor.opacity(0.8))
                    .frame(width: 4, height: 4)
                Text("DropSqueeze v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            #if DEBUG
            if !PurchaseManager.isRunningUnderTests {
                Button {
                    purchaseManager.isDebugProOverrideEnabled.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hammer.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(L10n.tr("Debug Pro"))
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(purchaseManager.isDebugProOverrideEnabled ? Color.orange : Color.secondary)
                    .background(
                        purchaseManager.isDebugProOverrideEnabled ? Color.orange.opacity(0.14) : DesignTokens.controlFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                purchaseManager.isDebugProOverrideEnabled ? Color.orange.opacity(0.45) : DesignTokens.cardBorder,
                                lineWidth: 0.75
                            )
                    )
                }
                .buttonStyle(.tactile)
            }
            #endif

            Button {
                NSApp.terminate(nil)
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.tr("退出"))
                    Text("⌘Q")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.softSurface(size: .mini))
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.top, 4)
    }

    // MARK: - Helpers

    private func icon(for kind: HistoryItem.Kind) -> String {
        switch kind {
        case .clipboardImage: return "doc.on.clipboard"
        case .imageFile: return "photo"
        case .videoFile: return "film"
        case .pdfFile: return "doc.text"
        }
    }

    private func iconBackgroundColor(for kind: HistoryItem.Kind) -> Color {
        switch kind {
        case .clipboardImage: return Color.blue.opacity(0.15)
        case .imageFile: return Color.purple.opacity(0.15)
        case .videoFile: return Color.orange.opacity(0.15)
        case .pdfFile: return Color.red.opacity(0.15)
        }
    }

    private func iconForegroundColor(for kind: HistoryItem.Kind) -> Color {
        switch kind {
        case .clipboardImage: return Color.blue
        case .imageFile: return Color.purple
        case .videoFile: return Color.orange
        case .pdfFile: return Color.red
        }
    }
}

enum VideoQuickEditAction: Int, CaseIterable, Identifiable {
    case compressClip = 0
    case gif = 1
    case audio = 2

    var id: Int { rawValue }
    @MainActor var title: String {
        switch self {
        case .compressClip: return L10n.tr("压缩所选片段")
        case .gif: return L10n.tr("导出 GIF")
        case .audio: return L10n.tr("提取 M4A 音频")
        }
    }

    var systemImage: String {
        switch self {
        case .compressClip: return "scissors"
        case .gif: return "gift"
        case .audio: return "waveform"
        }
    }
}

@MainActor
final class VideoQuickEditWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 480),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        self.window = window
        super.init()
        window.title = L10n.tr("视频轻编辑")
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        let hostingController = NSHostingController(
            rootView: VideoQuickEditView(
                model: model,
                hostWindow: window,
                onClose: { [weak window] in window?.close() }
            )
        )
        hostingController.sizingOptions = [.intrinsicContentSize]
        window.contentViewController = hostingController
        window.center()
        window.delegate = self
    }

    func show() {
        window.title = L10n.tr("视频轻编辑")
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: .videoQuickEditWindowWillClose, object: window)
    }
}

private extension Notification.Name {
    static let videoQuickEditWindowWillClose = Notification.Name("DropSqueeze.VideoQuickEditWindowWillClose")
}

struct VideoQuickEditView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var l10n = LocalizationManager.shared
    weak var hostWindow: NSWindow?
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var sourceURL: URL?
    @State private var sourceAccessActive = false
    @State private var videoLoadTask: Task<Void, Never>?
    @State private var player: AVPlayer?
    @State private var durationSeconds = 0.0
    @State private var startSeconds = 0.0
    @State private var endSeconds = 0.0
    @State private var action: VideoQuickEditAction = .compressClip
    @State private var gifFramesPerSecond = 15
    @State private var gifMaximumDimension = 720
    @State private var selectedOutputDirectory: URL?
    @State private var outputDirectoryAccessActive = false
    @State private var isProcessing = false
    @State private var progress = 0.0
    @State private var resultURL: URL?
    @State private var errorMessage: String?
    @State private var cancellation = VideoTranscoderCancellation()
    @State private var isDropTargeted = false
    @State private var isDropZoneHovered = false

    private var actionTabItems: [MatchedTabItem] {
        VideoQuickEditAction.allCases.map {
            MatchedTabItem(tag: $0.rawValue, title: $0.title, icon: $0.systemImage)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            videoStage
                .animation(DesignTokens.quickSpring, value: isDropTargeted)
                .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: receiveDroppedVideo)

            if durationSeconds >= VideoTrimRange.minimumDuration {
                trimRangeCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            optionsCard

            if isProcessing {
                processingBanner
                    .transition(.opacity)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }

            if let resultURL {
                resultBanner(for: resultURL)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            footerBar
        }
        .padding(18)
        .frame(width: 540)
        .animation(DesignTokens.smoothSpring, value: isProcessing)
        .animation(DesignTokens.smoothSpring, value: resultURL != nil)
        .animation(DesignTokens.smoothSpring, value: player != nil)
        .animation(DesignTokens.smoothSpring, value: durationSeconds >= VideoTrimRange.minimumDuration)
        .onReceive(NotificationCenter.default.publisher(for: .videoQuickEditWindowWillClose)) { notification in
            if let closedWindow = notification.object as? NSWindow, closedWindow === hostWindow {
                videoLoadTask?.cancel()
                videoLoadTask = nil
                player?.pause()
            }
        }
        .onDisappear {
            videoLoadTask?.cancel()
            videoLoadTask = nil
            if isProcessing { cancellation.cancel() }
            player?.pause()
            if sourceAccessActive {
                sourceURL?.stopAccessingSecurityScopedResource()
                sourceAccessActive = false
            }
            if outputDirectoryAccessActive {
                selectedOutputDirectory?.stopAccessingSecurityScopedResource()
                outputDirectoryAccessActive = false
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color(red: 0.10, green: 0.44, blue: 0.95)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 34, height: 34)
                Image(systemName: "scissors")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("视频轻编辑"))
                    .font(.system(size: 15, weight: .semibold))
                Text(L10n.tr("选择片段后压缩、转 GIF 或提取音频。原视频会完整保留。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            if sourceURL != nil {
                Button {
                    chooseVideo()
                } label: {
                    Label(L10n.tr("更换视频"), systemImage: "folder")
                }
                .buttonStyle(.softSurface(size: .small))
                .disabled(isProcessing)
            }
        }
    }

    @ViewBuilder
    private var videoStage: some View {
        if let player {
            VStack(spacing: 8) {
                VideoPlayer(player: player)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isDropTargeted ? Color.accentColor : DesignTokens.cardBorder, lineWidth: isDropTargeted ? 2 : 0.75)
                    )

                if let sourceURL {
                    HStack(spacing: 8) {
                        Image(systemName: "film")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        Text(sourceURL.lastPathComponent)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if durationSeconds > 0 {
                            Text(timeLabel(durationSeconds))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
                    )
                }
            }
        } else {
            Button {
                chooseVideo()
            } label: {
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(isDropTargeted || isDropZoneHovered ? Color.accentColor.opacity(0.16) : DesignTokens.controlFill)
                            .frame(width: 52, height: 52)
                        Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "film")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(isDropTargeted || isDropZoneHovered ? Color.accentColor : Color.secondary)
                    }
                    .scaleEffect(isDropTargeted ? 1.08 : 1.0)

                    VStack(spacing: 4) {
                        Text(L10n.tr("选择一个视频"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isDropTargeted ? Color.accentColor : Color.primary)
                        Text(L10n.tr("支持常见的 MOV、MP4 视频文件"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 200)
                .background(
                    isDropTargeted
                        ? Color.accentColor.opacity(0.08)
                        : (isDropZoneHovered ? DesignTokens.cardHoverFill : DesignTokens.cardFill),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDropTargeted || isDropZoneHovered ? Color.accentColor.opacity(isDropTargeted ? 1 : 0.45) : DesignTokens.cardBorder,
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.75 : 1, dash: [6, 4])
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(DesignTokens.quickSpring) {
                    isDropZoneHovered = hovering
                }
            }
        }
    }

    private var trimRangeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.tr("片段范围"))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(L10n.tr("%@ – %@ · 共 %@", timeLabel(startSeconds), timeLabel(endSeconds), timeLabel(endSeconds - startSeconds)))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            trimRangeTimelineBar

            HStack(spacing: 8) {
                Text(L10n.tr("开始"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { startSeconds },
                        set: { newValue in
                            let clamped = min(newValue, max(0, endSeconds - VideoTrimRange.minimumDuration))
                            startSeconds = clamped
                            scrubPlayer(to: clamped)
                        }
                    ),
                    in: 0...max(0, durationSeconds - VideoTrimRange.minimumDuration)
                )
                Text(timeLabel(startSeconds))
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 56, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Text(L10n.tr("结束"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { endSeconds },
                        set: { newValue in
                            let clamped = max(newValue, startSeconds + VideoTrimRange.minimumDuration)
                            endSeconds = clamped
                            scrubPlayer(to: clamped)
                        }
                    ),
                    in: min(durationSeconds, startSeconds + VideoTrimRange.minimumDuration)...durationSeconds
                )
                Text(timeLabel(endSeconds))
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 56, alignment: .trailing)
            }
        }
        .padding(12)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            MatchedTabBar(
                items: actionTabItems,
                selection: Binding(
                    get: { action.rawValue },
                    set: { rawValue in
                        if let next = VideoQuickEditAction(rawValue: rawValue) {
                            action = next
                        }
                    }
                ),
                stacked: true
            )
            .disabled(isProcessing)

            if action == .gif {
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("帧率"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Picker(L10n.tr("帧率"), selection: $gifFramesPerSecond) {
                            ForEach([12, 15, 24, 30], id: \.self) { Text("\($0) fps").tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 84)
                    }

                    HStack(spacing: 6) {
                        Text(L10n.tr("长边"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Picker(L10n.tr("长边"), selection: $gifMaximumDimension) {
                            ForEach([480, 720, 960, 1280], id: \.self) { Text("\($0) px").tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 88)
                    }
                    Spacer()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Rectangle()
                .fill(DesignTokens.subtleDivider)
                .frame(height: 0.75)

            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(outputLocationDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(L10n.tr("更改")) { chooseOutputDirectory() }
                    .buttonStyle(.softSurface(size: .mini))
                    .disabled(isProcessing)
            }
        }
        .padding(12)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
        .animation(DesignTokens.quickSpring, value: action)
    }

    private var processingBanner: some View {
        HStack(spacing: 8) {
            if action == .compressClip {
                ProgressView(value: progress)
                    .animation(DesignTokens.quickSpring, value: progress)
                Text("\(Int(progress * 100))%")
                    .font(.system(size: 10, design: .monospaced))
                    .contentTransition(.numericText())
                    .frame(width: 38, alignment: .trailing)
            } else {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.tr("正在导出…"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Button(L10n.tr("取消")) { cancellation.cancel() }
                .buttonStyle(.softSurface(size: .mini, destructive: true))
        }
    }

    private func resultBanner(for resultURL: URL) -> some View {
        HStack(spacing: 8) {
            Label(L10n.tr("已导出：%@", resultURL.lastPathComponent), systemImage: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(DesignTokens.emerald)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button(L10n.tr("打开")) { withResultAccess { _ = NSWorkspace.shared.open($0) } }
                .buttonStyle(.softSurface(size: .mini))
            Button(L10n.tr("显示")) { withResultAccess { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
                .buttonStyle(.softSurface(size: .mini))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(DesignTokens.emerald.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.emerald.opacity(0.24), lineWidth: 0.75)
        )
    }

    private var footerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(actionDetail)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Spacer()
                Button(L10n.tr("完成")) { closeWindow() }
                    .buttonStyle(.softSurface(size: .regular))
                    .keyboardShortcut(.cancelAction)

                Button {
                    Task { await processSelection() }
                } label: {
                    Label(isProcessing ? L10n.tr("处理中") : action.title, systemImage: action.systemImage)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 120)
                }
                .buttonStyle(.softSurface(prominent: true, size: .regular))
                .disabled(sourceURL == nil || durationSeconds < VideoTrimRange.minimumDuration || isProcessing)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func closeWindow() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private var trimRangeTimelineBar: some View {
        let safeDuration = max(durationSeconds, 0.01)
        let startFraction = max(0, min(1, startSeconds / safeDuration))
        let endFraction = max(startFraction, min(1, endSeconds / safeDuration))

        return GeometryReader { proxy in
            let width = proxy.size.width
            let startX = width * startFraction
            let spanWidth = max(6, width * (endFraction - startFraction))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DesignTokens.controlFill)
                    .frame(height: 6)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.75)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: spanWidth, height: 6)
                    .offset(x: startX)

                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
                    .shadow(color: Color.black.opacity(0.25), radius: 1.5, y: 0.5)
                    .offset(x: max(0, min(width - 8, startX - 2)))

                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
                    .shadow(color: Color.black.opacity(0.25), radius: 1.5, y: 0.5)
                    .offset(x: max(0, min(width - 8, startX + spanWidth - 6)))
            }
            .frame(height: 10)
        }
        .frame(height: 10)
    }

    private func scrubPlayer(to seconds: Double) {
        guard let player else { return }
        if player.rate != 0 {
            player.pause()
        }
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private var outputLocationDescription: String {
        selectedOutputDirectory?.lastPathComponent
            ?? model.outputFolderURL?.lastPathComponent
            ?? sourceURL?.deletingLastPathComponent().lastPathComponent
            ?? L10n.tr("原文件所在文件夹")
    }

    private var actionDetail: String {
        switch action {
        case .compressClip: return L10n.tr("按应用的视频压缩设置导出片段；长度约束仍会生效。")
        case .gif: return L10n.tr("GIF 片段最长 15 秒，帧率和长边可调整。")
        case .audio: return L10n.tr("仅提取所选范围内的音轨，保存为通用 M4A。")
        }
    }

    private func chooseVideo() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择要编辑的视频")
        panel.prompt = L10n.tr("选择视频")
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = false
        if let hostWindow {
            panel.beginSheetModal(for: hostWindow) { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    self.loadVideo(from: url)
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let url = panel.url else { return }
            loadVideo(from: url)
        }
    }

    private func receiveDroppedVideo(_ providers: [NSItemProvider]) -> Bool {
        guard !isProcessing,
              let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let u = item as? URL { url = u }
            else if let u = item as? NSURL { url = u as URL }
            else if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
                    ?? String(data: data, encoding: .utf8).flatMap { URL(string: $0) }
            } else if let text = item as? String {
                url = URL(string: text)
            } else {
                url = nil
            }
            guard let url, url.isFileURL else { return }
            let resolvedURL = (url as NSURL).isFileReferenceURL()
                ? ((url as NSURL).filePathURL ?? url)
                : url
            DispatchQueue.main.async {
                guard !self.isProcessing else { return }
                self.loadVideo(from: resolvedURL)
            }
        }
        return true
    }

    private func loadVideo(from url: URL) {
        videoLoadTask?.cancel()
        player?.pause()
        player = nil
        durationSeconds = 0
        startSeconds = 0
        endSeconds = 0
        if sourceAccessActive { sourceURL?.stopAccessingSecurityScopedResource() }
        sourceAccessActive = url.startAccessingSecurityScopedResource()
        sourceURL = url
        resultURL = nil
        errorMessage = nil
        videoLoadTask = Task {
            let startedAccess = url.startAccessingSecurityScopedResource()
            defer { if startedAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                guard !Task.isCancelled else { return }
                guard duration.isFinite, duration >= VideoTrimRange.minimumDuration else {
                    throw VideoTrimRangeError.invalidRange
                }
                durationSeconds = duration
                startSeconds = 0
                endSeconds = duration
                let nextPlayer = AVPlayer(url: url)
                player = nextPlayer
                nextPlayer.play()
            } catch {
                guard !Task.isCancelled else { return }
                player = nil
                durationSeconds = 0
                errorMessage = error.localizedDescription
            }
        }
    }

    private func chooseOutputDirectory() {
        Task { _ = await chooseOutputDirectoryAsync() }
    }

    @MainActor
    private func chooseOutputDirectoryAsync() async -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择轻编辑结果的保存文件夹")
        panel.prompt = L10n.tr("保存到此文件夹")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = selectedOutputDirectory ?? model.outputFolderURL
        let applySelection: (URL) -> URL = { url in
            if outputDirectoryAccessActive { selectedOutputDirectory?.stopAccessingSecurityScopedResource() }
            selectedOutputDirectory = url
            outputDirectoryAccessActive = url.startAccessingSecurityScopedResource()
            return url
        }
        if let hostWindow {
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: hostWindow) { response in
                    guard response == .OK, let url = panel.url else {
                        continuation.resume(returning: nil)
                        return
                    }
                    Task { @MainActor in
                        continuation.resume(returning: applySelection(url))
                    }
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            return applySelection(url)
        }
    }

    private func withResultAccess(_ perform: (URL) -> Void) {
        guard let resultURL else { return }
        let scopeURL = selectedOutputDirectory ?? model.outputFolderURL ?? resultURL
        let started = scopeURL.startAccessingSecurityScopedResource()
        defer { if started { scopeURL.stopAccessingSecurityScopedResource() } }
        perform(resultURL)
    }

    @MainActor
    private func processSelection() async {
        guard !isProcessing, let sourceURL else { return }
        if selectedOutputDirectory == nil,
           model.outputFolderURL == nil,
           !FileManager.default.isWritableFile(atPath: sourceURL.deletingLastPathComponent().path) {
            _ = await chooseOutputDirectoryAsync()
            guard selectedOutputDirectory != nil else { return }
        }
        isProcessing = true
        progress = 0
        resultURL = nil
        errorMessage = nil
        cancellation = VideoTranscoderCancellation()
        defer { isProcessing = false }

        let scopedOutputDirectory = selectedOutputDirectory ?? model.outputFolderURL
        let outputDirectory = scopedOutputDirectory ?? sourceURL.deletingLastPathComponent()
        let startedSourceAccess = sourceURL.startAccessingSecurityScopedResource()
        let startedOutputAccess = scopedOutputDirectory?.startAccessingSecurityScopedResource() ?? false
        defer {
            if startedSourceAccess { sourceURL.stopAccessingSecurityScopedResource() }
            if startedOutputAccess { scopedOutputDirectory?.stopAccessingSecurityScopedResource() }
        }

        do {
            if selectedOutputDirectory == nil, model.requiresOutputFolderAuthorization {
                throw AudioExtractionError.exportFailed("压缩结果文件夹无法访问，请重新选择保存位置")
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  FileManager.default.isWritableFile(atPath: outputDirectory.path) else {
                throw AudioExtractionError.exportFailed("没有写入输出文件夹的权限，请更换文件夹")
            }
            let range = try VideoTrimRange(
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                assetDurationSeconds: durationSeconds
            )
            let exportedURL: URL
            switch action {
            case .compressClip:
                exportedURL = try await VideoTranscoder.transcodeToSmallerMP4(
                    sourceURL,
                    preset: model.settings.videoOutputPreset,
                    codec: model.settings.videoCodecPreference,
                    bitrateTarget: model.settings.videoBitrateTarget,
                    maximumFrameRate: model.settings.videoFrameRate,
                    includesAudio: model.settings.videoIncludesAudio,
                    maximumSizeMB: model.settings.videoMaximumSizeMB,
                    trimRange: range,
                    requiresSmallerOutput: false,
                    outputDirectory: outputDirectory,
                    cancellation: cancellation,
                    onProgress: { value in
                        Task { @MainActor in progress = value }
                    }
                )
            case .gif:
                exportedURL = try await GIFGenerator.generateGIF(
                    from: sourceURL,
                    trimRange: range,
                    framesPerSecond: gifFramesPerSecond,
                    maximumDimension: gifMaximumDimension,
                    requiresSmallerOutput: false,
                    outputSuffix: "edited",
                    cancellation: cancellation,
                    outputDirectory: outputDirectory,
                    onProgress: { value in
                        Task { @MainActor in progress = value }
                    }
                )
            case .audio:
                exportedURL = try await AudioExtractor.extractM4A(
                    from: sourceURL,
                    trimRange: range,
                    cancellation: cancellation,
                    outputDirectory: outputDirectory
                )
            }
            model.registerGeneratedOutput(exportedURL)
            resultURL = exportedURL
            progress = 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func timeLabel(_ seconds: Double) -> String {
        L10n.tr("%0.2f 秒", seconds)
    }
}

struct ClipboardCollectionItemCard: View {
    @ObservedObject private var l10n = LocalizationManager.shared
    let item: ClipboardCollectionItem
    let onCopy: () -> Void
    let onRemove: () -> Void
    @State private var justCopied = false
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                preview
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text(item.displayName)
                    .font(.system(size: 9, weight: .medium))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.iconCircle(size: 20, destructive: true))
                .help(L10n.tr("从收集栏移除"))
                .accessibilityLabel(L10n.tr("从收集栏移除"))
            }

            Text("\(item.detail) · \(item.createdAt.formatted(.dateTime.hour().minute().locale(Locale(identifier: l10n.currentLanguage.rawValue))))")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                onCopy()
                withAnimation(DesignTokens.quickSpring) {
                    justCopied = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation(DesignTokens.quickSpring) {
                        justCopied = false
                    }
                }
            } label: {
                Label(
                    justCopied ? L10n.tr("已拷贝") : L10n.tr("放回剪贴板"),
                    systemImage: justCopied ? "checkmark" : "doc.on.clipboard"
                )
                .font(.system(size: 9, weight: .semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.softSurface(prominent: justCopied, tint: justCopied ? DesignTokens.emerald : .accentColor, size: .mini, fullWidth: true, allowsMultiline: true))
        }
        .padding(7)
        .frame(width: 184, height: 124)
        .background(
            isHovered ? DesignTokens.cardHoverFill : DesignTokens.cardFill,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    justCopied ? DesignTokens.emerald.opacity(0.45) : (isHovered ? DesignTokens.cardHoverBorder : DesignTokens.cardBorder),
                    lineWidth: 0.75
                )
        )
        .onHover { hovering in
            withAnimation(DesignTokens.quickSpring) {
                isHovered = hovering
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        if let thumbnailData = item.thumbnailData, let image = NSImage(data: thumbnailData) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                Image(systemName: item.isImage ? "photo" : "doc.on.doc")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}
