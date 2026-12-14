//
//  DropShelfComponents.swift
//  DropSqueeze
//
//  Created by lijianzhong on 2026/12/12.
//

import AppKit
import QuickLookThumbnailing
import SwiftUI

// MARK: - Thumbnail Cache & Views

@MainActor
final class ShelfThumbnailCache {
    static let shared = ShelfThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 120
    }

    func cachedThumbnail(for url: URL, size: CGSize) -> NSImage? {
        let key = cacheKey(for: url, size: size)
        return cache.object(forKey: key as NSString)
    }

    func thumbnail(for url: URL, size: CGSize) async -> NSImage? {
        guard !HistoryItem.isTrashedURL(url) else { return nil }
        let key = cacheKey(for: url, size: size)
        if let existing = cache.object(forKey: key as NSString) {
            return existing
        }

        let startedAccess = url.startAccessingSecurityScopedResource()
        guard FileManager.default.fileExists(atPath: url.path),
              FileManager.default.isReadableFile(atPath: url.path) else {
            if startedAccess {
                url.stopAccessingSecurityScopedResource()
            }
            return nil
        }

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )

        let generated: NSImage? = await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }

        let resolved = generated ?? NSWorkspace.shared.icon(forFile: url.path)
        if startedAccess {
            url.stopAccessingSecurityScopedResource()
        }
        cache.setObject(resolved, forKey: key as NSString)
        return resolved
    }

    private func cacheKey(for url: URL, size: CGSize) -> String {
        if HistoryItem.isTrashedURL(url) {
            return "\(url.path)|trashed|\(Int(size.width))x\(Int(size.height))"
        }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = Int64((values?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let fileSize = values?.fileSize ?? 0
        return "\(url.path)|\(mtime)|\(fileSize)|\(Int(size.width))x\(Int(size.height))"
    }
}

struct ShelfThumbnailView: View {
    let url: URL?
    let kind: HistoryItem.Kind
    var size: CGFloat = 42
    var cornerRadius: CGFloat = 9
    var showBadge: Bool = true
    var refreshToken: Int64 = 0

    @State private var image: NSImage?

    private var placeholderSymbol: String {
        switch kind {
        case .videoFile: return "film"
        case .pdfFile: return "doc.richtext"
        case .imageFile, .clipboardImage: return "photo"
        }
    }

    private var badgeSymbol: String? {
        guard showBadge else { return nil }
        switch kind {
        case .videoFile: return "play.fill"
        case .pdfFile: return "doc.fill"
        case .imageFile, .clipboardImage: return nil
        }
    }

    private var taskKey: String {
        "\(url?.path ?? "none")-\(refreshToken)-\(Int(size))"
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        DesignTokens.controlFill
                        Image(systemName: placeholderSymbol)
                            .font(.system(size: size * 0.36, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
            )

            if let badgeSymbol {
                Image(systemName: badgeSymbol)
                    .font(.system(size: max(7, size * 0.18), weight: .bold))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Color.black.opacity(0.65), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                    .offset(x: 2, y: 2)
            }
        }
        .task(id: taskKey) {
            guard let url else {
                image = nil
                return
            }
            let targetSize = CGSize(width: size * 2, height: size * 2)
            if let cached = ShelfThumbnailCache.shared.cachedThumbnail(for: url, size: targetSize) {
                image = cached
                return
            }
            let loaded = await ShelfThumbnailCache.shared.thumbnail(for: url, size: targetSize)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

struct StackedThumbnailsView: View {
    let items: [HistoryItem]
    var size: CGFloat = 42

    private var previewItems: [HistoryItem] {
        Array(items.prefix(3))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                ForEach(Array(previewItems.enumerated().reversed()), id: \.element.id) { index, item in
                    let angle: Double = index == 0 ? 0 : (index == 1 ? 6 : -6)
                    let offsetX: CGFloat = index == 0 ? 0 : (index == 1 ? 3 : -3)
                    let offsetY: CGFloat = index == 0 ? 0 : (index == 1 ? 1.5 : 2)
                    ShelfThumbnailView(
                        url: item.resolvedOutputURL,
                        kind: item.kind,
                        size: size - 4,
                        cornerRadius: 8,
                        showBadge: false,
                        refreshToken: item.resultBytes
                    )
                    .rotationEffect(.degrees(angle))
                    .offset(x: offsetX, y: offsetY)
                    .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
                }
            }
            .frame(width: size + 6, height: size + 4)

            if items.count > 1 {
                Text("\(items.count)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.accentColor, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(0.22), radius: 2, y: 1)
                    .offset(x: 4, y: -3)
            }
        }
    }
}

// MARK: - Native Multi-File Drag Out Overlay

struct NativeFileDragOverlay: NSViewRepresentable {
    let urls: [URL]
    var onClick: (() -> Void)? = nil
    var onDragBegan: (() -> Void)? = nil
    var onDragEnded: ((NSDragOperation) -> Void)? = nil

    func makeNSView(context: Context) -> FileDragOverlayNSView {
        let view = FileDragOverlayNSView()
        view.urls = urls
        view.onClick = onClick
        view.onDragBegan = onDragBegan
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: FileDragOverlayNSView, context: Context) {
        nsView.urls = urls
        nsView.onClick = onClick
        nsView.onDragBegan = onDragBegan
        nsView.onDragEnded = onDragEnded
    }
}

final class FileDragOverlayNSView: NSView, NSDraggingSource {
    var urls: [URL] = [] {
        didSet {
            window?.invalidateCursorRects(for: self)
        }
    }
    var onClick: (() -> Void)? {
        didSet {
            if (oldValue == nil) != (onClick == nil) {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((NSDragOperation) -> Void)?

    private var mouseDownEvent: NSEvent?
    private var mouseDownPoint: NSPoint?
    private var didInitiateDrag = false
    private var activeScopedURLs: [URL] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for url in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        discardCursorRects()
        if onClick != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        } else if !urls.isEmpty {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didInitiateDrag = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didInitiateDrag,
              let startEvent = mouseDownEvent,
              let startPoint = mouseDownPoint,
              !urls.isEmpty else {
            super.mouseDragged(with: event)
            return
        }

        let currentPoint = convert(event.locationInWindow, from: nil)
        let distance = hypot(currentPoint.x - startPoint.x, currentPoint.y - startPoint.y)
        guard distance >= 4 else { return }

        releaseActiveScopedURLs()
        var validURLs: [URL] = []
        for url in urls {
            let started = url.startAccessingSecurityScopedResource()
            if FileManager.default.fileExists(atPath: url.path) {
                validURLs.append(url)
                if started { activeScopedURLs.append(url) }
            } else if started {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard !validURLs.isEmpty else {
            releaseActiveScopedURLs()
            return
        }

        didInitiateDrag = true
        let draggingItems: [NSDraggingItem] = validURLs.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let previewSize = NSSize(width: 44, height: 44)
            let previewImage = ShelfThumbnailCache.shared.cachedThumbnail(for: url, size: CGSize(width: 88, height: 88))
                ?? NSWorkspace.shared.icon(forFile: url.path)
            let offset = CGFloat(min(index, 3)) * 5
            let frame = NSRect(
                x: currentPoint.x - previewSize.width / 2 + offset,
                y: currentPoint.y - previewSize.height / 2 - offset,
                width: previewSize.width,
                height: previewSize.height
            )
            item.setDraggingFrame(frame, contents: previewImage)
            return item
        }

        onDragBegan?()
        beginDraggingSession(with: draggingItems, event: startEvent, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let startPoint = mouseDownPoint
        let wasDrag = didInitiateDrag
        mouseDownEvent = nil
        mouseDownPoint = nil
        didInitiateDrag = false

        if !wasDrag, let startPoint, let onClick {
            let upPoint = convert(event.locationInWindow, from: nil)
            let distance = hypot(upPoint.x - startPoint.x, upPoint.y - startPoint.y)
            if bounds.contains(upPoint) && distance < 6 && event.clickCount == 1 {
                onClick()
                return
            }
        }
        super.mouseUp(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        releaseActiveScopedURLs()
        mouseDownEvent = nil
        mouseDownPoint = nil
        didInitiateDrag = false
        onDragEnded?(operation)
    }

    private func releaseActiveScopedURLs() {
        for url in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
    }
}

// MARK: - Shake-to-Summon Detector

struct FileDragShakeDetector {
    private struct Sample {
        let x: CGFloat
        let timestamp: TimeInterval
    }

    var windowDuration: TimeInterval = 0.48
    var minimumLegDistance: CGFloat = 24
    var requiredReversals: Int = 3
    var cooldownDuration: TimeInterval = 1.2

    private var samples: [Sample] = []
    private var lastTriggeredAt: TimeInterval = -.infinity

    mutating func reset() {
        samples.removeAll()
    }

    mutating func record(x: CGFloat, timestamp: TimeInterval) -> Bool {
        if timestamp - lastTriggeredAt < cooldownDuration {
            return false
        }

        samples.removeAll { timestamp - $0.timestamp > windowDuration }
        samples.append(Sample(x: x, timestamp: timestamp))
        guard samples.count >= 4 else { return false }

        var anchorX = samples[0].x
        var direction = 0
        var reversals = 0

        for sample in samples.dropFirst() {
            if direction == 0 {
                if sample.x - anchorX >= minimumLegDistance {
                    direction = 1
                    anchorX = sample.x
                } else if anchorX - sample.x >= minimumLegDistance {
                    direction = -1
                    anchorX = sample.x
                }
            } else if direction == 1 {
                if sample.x > anchorX {
                    anchorX = sample.x
                } else if anchorX - sample.x >= minimumLegDistance {
                    direction = -1
                    anchorX = sample.x
                    reversals += 1
                }
            } else {
                if sample.x < anchorX {
                    anchorX = sample.x
                } else if sample.x - anchorX >= minimumLegDistance {
                    direction = 1
                    anchorX = sample.x
                    reversals += 1
                }
            }
        }

        if reversals >= requiredReversals {
            lastTriggeredAt = timestamp
            samples.removeAll()
            return true
        }
        return false
    }
}
