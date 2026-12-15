import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class FloatingPillPanelController {
    static let canvasShadowPadding: CGFloat = 14
    private static let baseCanvasWidth: CGFloat = 470
    private static let canvasHeight: CGFloat = 56

    /// Canvas width (including shadow padding) needed for the pill's current action set.
    /// The pill gains compact quick-adjust buttons for image results and an OCR button
    /// when recognized text is available, so the HUD widens instead of squeezing its copy.
    static func canvasWidth(quickAdjust: Bool, hasRecognizedText: Bool) -> CGFloat {
        var core = baseCanvasWidth
        if quickAdjust { core += 52 }
        if hasRecognizedText { core += 108 }
        return core + canvasShadowPadding * 2
    }

    private let panel: NSPanel
    private let model: AppModel
    private var dismissTimer: Timer?
    private var presentationGeneration = 0
    private var isHovered = false
    private let autoDismissDelay: TimeInterval = 4.5
    private let resumeDismissDelay: TimeInterval = 2.0

    deinit {
        dismissTimer?.invalidate()
    }

    init(model: AppModel) {
        self.model = model
        let pad = Self.canvasShadowPadding
        let size = NSSize(width: Self.baseCanvasWidth + pad * 2, height: Self.canvasHeight + pad * 2)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false

        let view = FloatingPillView(
            model: model,
            usesCanvasPadding: true,
            onClose: { [weak self] in
                self?.dismiss()
            },
            onHoverChanged: { [weak self] hovering in
                self?.setHovered(hovering)
            }
        )
        panel.contentView = NSHostingView(rootView: view)

        model.showFloatingPillHandler = { [weak self] in
            self?.show()
        }
    }

    func show() {
        presentationGeneration += 1
        dismissTimer?.invalidate()
        dismissTimer = nil

        let width = Self.canvasWidth(
            quickAdjust: model.canQuickAdjustLatestOutput,
            hasRecognizedText: !(model.latestRecognizedText ?? "").isEmpty
        )
        let size = NSSize(
            width: width,
            height: Self.canvasHeight + Self.canvasShadowPadding * 2
        )
        var resizedFrame = panel.frame
        resizedFrame.size = size
        panel.setFrame(resizedFrame, display: false)

        guard let target = targetFrame() else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(target, display: true)
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
        } else {
            var startFrame = target
            startFrame.origin.y += 10
            panel.setFrame(startFrame, display: false)
            panel.alphaValue = 0.0
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1.0
            }
        }

        if !isHovered {
            scheduleDismissTimer(delay: autoDismissDelay)
        }
    }

    func dismiss() {
        presentationGeneration += 1
        let generation = presentationGeneration
        dismissTimer?.invalidate()
        dismissTimer = nil
        isHovered = false

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }

        var endFrame = panel.frame
        endFrame.origin.y += 6

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(endFrame, display: true)
            panel.animator().alphaValue = 0.0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func setHovered(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            dismissTimer?.invalidate()
            dismissTimer = nil
        } else if panel.isVisible {
            scheduleDismissTimer(delay: resumeDismissDelay)
        }
    }

    private func scheduleDismissTimer(delay: TimeInterval) {
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss()
            }
        }
    }

    private func targetFrame() -> NSRect? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        let origin = NSPoint(
            x: frame.midX - size.width / 2,
            y: frame.maxY - size.height + Self.canvasShadowPadding - 10
        )
        return NSRect(origin: origin, size: size)
    }
}

struct FloatingPillView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var l10n = LocalizationManager.shared
    var usesCanvasPadding: Bool = false
    let onClose: () -> Void
    var onHoverChanged: ((Bool) -> Void)? = nil
    @State private var copiedTextNotice = false
    @State private var isDragHandleHovered = false

    private var currentOutputURL: URL? {
        guard let item = model.history.first,
              item.kind != .clipboardImage,
              let url = item.resolvedOutputURL else { return nil }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var body: some View {
        let outputURL = currentOutputURL
        HStack(spacing: 10) {
            // Drag source or status icon
            if let outputURL {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor, Color.accentColor.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 28, height: 28)
                        .shadow(
                            color: Color.accentColor.opacity(isDragHandleHovered ? 0.55 : 0.35),
                            radius: isDragHandleHovered ? 6 : 4,
                            y: 1
                        )

                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
                .scaleEffect(isDragHandleHovered ? 1.08 : 1.0)
                .animation(DesignTokens.quickSpring, value: isDragHandleHovered)
                .contentShape(Circle())
                .onHover { hovering in
                    isDragHandleHovered = hovering
                }
                .onDrag { NSItemProvider(object: outputURL as NSURL) }
                .help(L10n.tr("按住直接拖放"))
            } else {
                ZStack {
                    Circle()
                        .fill(DesignTokens.emerald.opacity(0.18))
                        .frame(width: 28, height: 28)
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DesignTokens.emerald)
                }
            }

            // Description Info
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(L10n.tr("压缩完成"))
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if let item = model.history.first {
                        let isConversion = item.kind == .imageFile && item.resultBytes >= item.originalBytes
                        Text(isConversion ? L10n.tr("格式转换") : "−\(model.formattedSize(item.savedBytes))")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(DesignTokens.emerald)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(DesignTokens.emerald.opacity(0.16), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(DesignTokens.emerald.opacity(0.32), lineWidth: 0.5)
                            )
                    }
                }

                if let outputURL {
                    Text(L10n.tr("直接拖拽放入微信/邮件 · %@", outputURL.lastPathComponent))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DesignTokens.floatingSecondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.middle)
                        .help(outputURL.lastPathComponent)
                } else if model.history.first?.kind == .clipboardImage {
                    Text(L10n.tr("已替换剪贴板 · 按 ⌘V 立即粘贴"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DesignTokens.floatingSecondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }

            Spacer(minLength: 4)

            if model.canQuickAdjustLatestOutput {
                HStack(spacing: 4) {
                    Button("50%") {
                        model.downscaleLatestOutput()
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("将结果分辨率缩小 50%"))
                    .accessibilityLabel(L10n.tr("将结果分辨率缩小 50%"))

                    Button(L10n.tr("再压")) {
                        model.recompressLatestOutput()
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("以更低画质再次压缩"))
                    .accessibilityLabel(L10n.tr("以更低画质再次压缩"))
                }
            }

            // OCR button if text was recognized
            if let recognizedText = model.latestRecognizedText, !recognizedText.isEmpty {
                Button {
                    model.copyLatestRecognizedText()
                    withAnimation(DesignTokens.quickSpring) {
                        copiedTextNotice = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation(DesignTokens.quickSpring) {
                            copiedTextNotice = false
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedTextNotice ? "checkmark" : "text.viewfinder")
                            .font(.system(size: 9, weight: .bold))
                        Text(copiedTextNotice ? L10n.tr("已拷贝") : L10n.tr("提取文字"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        (copiedTextNotice ? DesignTokens.emerald : Color.accentColor).opacity(0.18),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                (copiedTextNotice ? DesignTokens.emerald : Color.accentColor).opacity(0.35),
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(copiedTextNotice ? DesignTokens.emerald : Color.accentColor)
                }
                .buttonStyle(.tactile)
                .animation(DesignTokens.quickSpring, value: copiedTextNotice)
                .help(L10n.tr("一键复制截图中识别到的纯文本"))
            }

            // Close button
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.iconCircle(size: 20))
            .help(L10n.tr("关闭"))
            .accessibilityLabel(L10n.tr("关闭"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .floatingSurface(cornerRadius: 16)
        .padding(usesCanvasPadding ? 14 : 0)
        .onHover { hovering in
            onHoverChanged?(hovering)
        }
    }
}
