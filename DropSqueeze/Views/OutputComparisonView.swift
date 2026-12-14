import AVKit
import AppKit
import PDFKit
import SwiftUI

enum ImageComparisonMode: String, CaseIterable, Identifiable {
    case split = "卷帘对比"
    case sideBySide = "并排对比"

    var id: String { rawValue }
}

@MainActor
final class OutputComparisonWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow

    override init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        self.window = window
        super.init()
        window.title = L10n.tr("画质与细节对比")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    func windowWillClose(_ notification: Notification) {
        window.contentViewController = nil
    }

    func show(item: HistoryItem) {
        window.title = L10n.tr("画质与细节对比")
        let hostingController = NSHostingController(
            rootView: OutputComparisonView(
                item: item,
                onClose: { [weak window] in window?.close() }
            )
        )
        hostingController.sizingOptions = [.intrinsicContentSize]
        window.contentViewController = hostingController
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct OutputComparisonView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var l10n = LocalizationManager.shared
    let item: HistoryItem
    var onClose: (() -> Void)?

    @State private var comparisonMode: ImageComparisonMode = .split
    @State private var sourceImage: NSImage?
    @State private var outputImage: NSImage?
    @State private var sourcePlayer: AVPlayer?
    @State private var outputPlayer: AVPlayer?
    @State private var sourcePDF: PDFDocument?
    @State private var outputPDF: PDFDocument?
    @State private var scopedURLs: [URL] = []

    private var isVideo: Bool { item.kind == .videoFile }
    private var isPDF: Bool { item.kind == .pdfFile }
    private var isImage: Bool { item.kind == .imageFile }

    var body: some View {
        VStack(spacing: 14) {
            // Header Bar
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(L10n.tr("画质与细节对比"))
                            .font(.system(size: 15, weight: .bold))
                        if item.kind == .imageFile && item.resultBytes >= item.originalBytes {
                            StatusBadge(title: L10n.tr("格式转换"), color: .secondary, isSubtle: true)
                        } else {
                            StatusBadge(
                                title: L10n.tr("节省 %@", ByteCountFormatter.string(fromByteCount: item.savedBytes, countStyle: .file)),
                                systemImage: "sparkles",
                                color: .accentColor
                            )
                        }
                    }
                    Text(item.kind == .clipboardImage && item.name == "剪贴板图片" ? L10n.tr("剪贴板图片") : item.name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if isImage && sourceImage != nil && outputImage != nil {
                    Picker(L10n.tr("模式"), selection: $comparisonMode) {
                        ForEach(ImageComparisonMode.allCases) { mode in
                            Text(L10n.tr(mode.rawValue)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }

                Button(L10n.tr("完成")) { closeWindow() }
                    .buttonStyle(.softSurface(prominent: true, size: .regular))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 2)

            // Main Comparison Display
            Group {
                if isImage && comparisonMode == .split, let sourceImage, let outputImage {
                    SplitImageView(
                        sourceImage: sourceImage,
                        outputImage: outputImage,
                        originalBytes: item.originalBytes,
                        resultBytes: item.resultBytes,
                        sourceDetails: item.sourceDetails?.summary,
                        outputDetails: item.outputDetails?.summary
                    )
                    .transition(.opacity)
                } else {
                    HStack(spacing: 14) {
                        comparisonPanel(
                            title: L10n.tr("压缩前原件"),
                            size: item.originalBytes,
                            details: item.sourceDetails?.summary,
                            image: sourceImage,
                            player: sourcePlayer,
                            pdf: sourcePDF
                        )
                        comparisonPanel(
                            title: L10n.tr("压缩后结果"),
                            size: item.resultBytes,
                            details: item.outputDetails?.summary,
                            image: outputImage,
                            player: outputPlayer,
                            pdf: outputPDF
                        )
                    }
                    .transition(.opacity)
                }
            }
            .animation(DesignTokens.quickSpring, value: comparisonMode)

            if isVideo {
                HStack(spacing: 4) {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 10))
                    Text(L10n.tr("视频预览默认静音；两侧可分别播放和拖动进度条比对关键帧画质。"))
                        .font(.system(size: 11))
                }
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(width: 840, height: 520)
        .onExitCommand { closeWindow() }
        .onAppear(perform: loadPreviews)
        .onDisappear(perform: releaseAccess)
    }

    private func closeWindow() {
        if let onClose { onClose() } else { dismiss() }
    }

    @ViewBuilder
    private func comparisonPanel(
        title: String,
        size: Int64,
        details: String?,
        image: NSImage?,
        player: AVPlayer?,
        pdf: PDFDocument?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let details, !details.isEmpty {
                        Text(details)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DesignTokens.cardFill)

                if image != nil && player == nil && pdf == nil {
                    CheckerboardBackground(tileSize: 10)
                }

                Group {
                    if let player {
                        VideoPlayer(player: player)
                    } else if let pdf {
                        PDFDocumentPreview(document: pdf)
                    } else if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                            Text(L10n.tr("无法预览"))
                                .font(.callout)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadPreviews() {
        releaseAccess()
        guard let sourceURL = item.resolvedSourceURL,
              let outputURL = item.resolvedOutputURL else { return }
        for url in [sourceURL, outputURL] where url.startAccessingSecurityScopedResource() {
            scopedURLs.append(url)
        }

        let canReadSource = !HistoryItem.isTrashedURL(sourceURL) && FileManager.default.isReadableFile(atPath: sourceURL.path)
        let canReadOutput = !HistoryItem.isTrashedURL(outputURL) && FileManager.default.isReadableFile(atPath: outputURL.path)

        if isVideo {
            if canReadSource {
                let source = AVPlayer(url: sourceURL)
                source.isMuted = true
                sourcePlayer = source
            }
            if canReadOutput {
                let output = AVPlayer(url: outputURL)
                output.isMuted = true
                outputPlayer = output
            }
        } else if isPDF {
            if canReadSource { sourcePDF = PDFDocument(url: sourceURL) }
            if canReadOutput { outputPDF = PDFDocument(url: outputURL) }
        } else {
            if canReadSource { sourceImage = NSImage(contentsOf: sourceURL) }
            if canReadOutput { outputImage = NSImage(contentsOf: outputURL) }
        }
    }

    private func releaseAccess() {
        sourcePlayer?.pause()
        outputPlayer?.pause()
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
        sourcePlayer = nil
        outputPlayer = nil
        sourcePDF = nil
        outputPDF = nil
        sourceImage = nil
        outputImage = nil
    }
}

struct SplitImageView: View {
    let sourceImage: NSImage
    let outputImage: NSImage
    let originalBytes: Int64
    let resultBytes: Int64
    let sourceDetails: String?
    let outputDetails: String?

    @State private var sliderFraction: CGFloat = 0.5
    @State private var isDragging = false
    @State private var isHoveringCanvas = false
    @State private var cursorPushed = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let dividerX = max(10, min(width - 10, width * sliderFraction))

            ZStack(alignment: .leading) {
                CheckerboardBackground(tileSize: 10)
                    .frame(width: width, height: height)

                // Background layer: Output (compressed image)
                Image(nsImage: outputImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: height)

                // Foreground layer: Source (original image), clipped to the left of divider
                Image(nsImage: sourceImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: height)
                    .mask(
                        HStack(spacing: 0) {
                            Rectangle()
                                .frame(width: dividerX, height: height)
                            Spacer(minLength: 0)
                        }
                    )

                // Divider line
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.15),
                                isDragging ? Color.accentColor : Color.white.opacity(0.95),
                                Color.white.opacity(0.15)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: isDragging ? 2.5 : 2)
                    .shadow(color: .black.opacity(0.45), radius: 3)
                    .position(x: dividerX, y: height / 2)

                // Draggable handle with glass & specular stroke
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 34, height: 34)
                    .overlay(
                        Circle()
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        isDragging ? Color.accentColor : Color.white.opacity(0.92),
                                        isDragging ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.32)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: isDragging ? 2 : 1.5
                            )
                    )
                    .overlay(
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(isDragging ? Color.accentColor : Color.primary)
                    )
                    .scaleEffect(isDragging ? 1.12 : (isHoveringCanvas ? 1.05 : 1.0))
                    .shadow(
                        color: isDragging ? Color.accentColor.opacity(0.35) : Color.black.opacity(0.4),
                        radius: isDragging ? 8 : 6,
                        y: 2
                    )
                    .animation(DesignTokens.quickSpring, value: isDragging)
                    .animation(DesignTokens.quickSpring, value: isHoveringCanvas)
                    .position(x: dividerX, y: height / 2)

                // Floating Corner Badges
                VStack {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("原件 · %@", ByteCountFormatter.string(fromByteCount: originalBytes, countStyle: .file)))
                                .font(.system(size: 11, weight: .bold))
                            if let sourceDetails, !sourceDetails.isEmpty {
                                Text(sourceDetails)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(DesignTokens.panelTopBorder.opacity(0.75), lineWidth: 0.75)
                        )
                        .opacity(sliderFraction < 0.20 ? 0.35 : 1.0)
                        .animation(DesignTokens.quickSpring, value: sliderFraction < 0.20)
                        .padding(12)

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            Text(L10n.tr("压缩后 · %@", ByteCountFormatter.string(fromByteCount: resultBytes, countStyle: .file)))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                            if let outputDetails, !outputDetails.isEmpty {
                                Text(outputDetails)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(DesignTokens.panelTopBorder.opacity(0.75), lineWidth: 0.75)
                        )
                        .opacity(sliderFraction > 0.80 ? 0.35 : 1.0)
                        .animation(DesignTokens.quickSpring, value: sliderFraction > 0.80)
                        .padding(12)
                    }

                    Spacer()

                    Text(L10n.tr("左右拖拽滑块对比画质细节 · 双击滑块复位"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4.5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(DesignTokens.panelTopBorder.opacity(0.65), lineWidth: 0.75)
                        )
                        .padding(.bottom, 10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                isHoveringCanvas = hovering
                if hovering && !cursorPushed {
                    NSCursor.resizeLeftRight.push()
                    cursorPushed = true
                } else if !hovering && cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard width > 0 else { return }
                        if !isDragging { isDragging = true }
                        let fraction = value.location.x / width
                        sliderFraction = max(0.02, min(0.98, fraction))
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2)
                    .onEnded {
                        withAnimation(DesignTokens.smoothSpring) {
                            sliderFraction = 0.5
                        }
                    }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PDFDocumentPreview: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysAsBook = false
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        view.autoScales = true
    }
}
