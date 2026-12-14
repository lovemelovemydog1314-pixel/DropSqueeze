import AppKit
import Combine
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Pod State & Layout Engine

enum DropZoneDisplayState: Equatable {
    case hidden
    case peeking
    case expanded
}

enum DropZoneSnapLayout {
    static let defaultVerticalRatio: Double = 0.55
    static let minVerticalRatio: Double = 0.12
    static let maxVerticalRatio: Double = 0.88

    static func clampedRatio(_ ratio: Double) -> Double {
        min(maxVerticalRatio, max(minVerticalRatio, ratio))
    }

    static func snapTarget(
        for frame: NSRect,
        in visibleFrame: NSRect,
        snapThreshold: CGFloat = 44
    ) -> (position: DropZoneDockPosition, verticalRatio: Double) {
        let usableHeight = max(1, visibleFrame.height - frame.height)
        let rawRatio = Double((frame.minY - visibleFrame.minY) / usableHeight)
        let verticalRatio = clampedRatio(rawRatio)

        let distLeft = abs(frame.minX - visibleFrame.minX)
        let distRight = abs(visibleFrame.maxX - frame.maxX)
        let distTop = abs(visibleFrame.maxY - frame.maxY)

        if distTop <= snapThreshold && distTop <= distLeft && distTop <= distRight {
            return (.topNotch, verticalRatio)
        }
        if distLeft <= snapThreshold && distLeft <= distRight {
            return (.leftEdge, verticalRatio)
        }
        if distRight <= snapThreshold {
            return (.rightEdge, verticalRatio)
        }
        return (.floating, verticalRatio)
    }

    static func expandedFrame(
        size: NSSize,
        position: DropZoneDockPosition,
        verticalRatio: Double,
        savedFloatingTopLeft: NSPoint?,
        visibleFrame: NSRect,
        screenFrame: NSRect,
        hasNotch: Bool
    ) -> NSRect {
        let clamped = clampedRatio(verticalRatio)
        switch position {
        case .topNotch:
            let topMargin: CGFloat = hasNotch ? 2 : 8
            let origin = NSPoint(
                x: screenFrame.midX - size.width / 2,
                y: visibleFrame.maxY - size.height - topMargin
            )
            return NSRect(origin: origin, size: size)

        case .leftEdge:
            let usableHeight = max(0, visibleFrame.height - size.height - 24)
            let y = visibleFrame.minY + 12 + usableHeight * CGFloat(clamped)
            return NSRect(origin: NSPoint(x: visibleFrame.minX + 10, y: y), size: size)

        case .rightEdge:
            let usableHeight = max(0, visibleFrame.height - size.height - 24)
            let y = visibleFrame.minY + 12 + usableHeight * CGFloat(clamped)
            return NSRect(origin: NSPoint(x: visibleFrame.maxX - size.width - 10, y: y), size: size)

        case .floating:
            if let saved = savedFloatingTopLeft {
                let x = min(visibleFrame.maxX - size.width - 8, max(visibleFrame.minX + 8, saved.x))
                let topY = min(visibleFrame.maxY - 8, max(visibleFrame.minY + size.height + 8, saved.y))
                return NSRect(origin: NSPoint(x: x, y: topY - size.height), size: size)
            }
            let origin = NSPoint(
                x: screenFrame.midX - size.width / 2,
                y: visibleFrame.maxY - size.height - 12
            )
            return NSRect(origin: origin, size: size)
        }
    }

    static func peekingFrame(
        position: DropZoneDockPosition,
        verticalRatio: Double,
        visibleFrame: NSRect,
        screenFrame: NSRect,
        hasNotch: Bool
    ) -> NSRect {
        let clamped = clampedRatio(verticalRatio)
        switch position {
        case .leftEdge:
            let size = NSSize(width: 24, height: 76)
            let usableHeight = max(0, visibleFrame.height - size.height - 32)
            let y = visibleFrame.minY + 16 + usableHeight * CGFloat(clamped)
            return NSRect(origin: NSPoint(x: visibleFrame.minX, y: y), size: size)

        case .rightEdge:
            let size = NSSize(width: 24, height: 76)
            let usableHeight = max(0, visibleFrame.height - size.height - 32)
            let y = visibleFrame.minY + 16 + usableHeight * CGFloat(clamped)
            return NSRect(origin: NSPoint(x: visibleFrame.maxX - size.width, y: y), size: size)

        case .topNotch, .floating:
            let size = NSSize(width: 120, height: 28)
            let topMargin: CGFloat = hasNotch ? 2 : 6
            let origin = NSPoint(
                x: screenFrame.midX - size.width / 2,
                y: visibleFrame.maxY - size.height - topMargin
            )
            return NSRect(origin: origin, size: size)
        }
    }
}

@MainActor
final class DropPodControllerState: ObservableObject {
    @Published var displayState: DropZoneDisplayState = .expanded
    @Published var isContentVisible = true
    @Published var isExternalFileDragActive = false
    @Published var isDropTargeted = false
    @Published var activeModifierMode: DropModifierMode = .standard
    @Published var isHovered = false
    @Published var isNotchAttached = false
    @Published var isBatchExpanded = false
    @Published var snappingPreviewEdge: DropZoneDockPosition?
}

final class DropReceivingContainerView: NSView {
    private let podState: DropPodControllerState
    private let onDragSessionChanged: (Bool) -> Void
    private let onFilesDropped: ([URL], DropModifierMode) -> Void
    private let onPointerHoverChanged: (Bool) -> Void
    private var hoverTrackingArea: NSTrackingArea?

    init(
        hostedView: NSView,
        podState: DropPodControllerState,
        onDragSessionChanged: @escaping (Bool) -> Void,
        onFilesDropped: @escaping ([URL], DropModifierMode) -> Void,
        onPointerHoverChanged: @escaping (Bool) -> Void
    ) {
        self.podState = podState
        self.onDragSessionChanged = onDragSessionChanged
        self.onFilesDropped = onFilesDropped
        self.onPointerHoverChanged = onPointerHoverChanged
        super.init(frame: .zero)

        hostedView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostedView)
        NSLayoutConstraint.activate([
            hostedView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostedView.topAnchor.constraint(equalTo: topAnchor),
            hostedView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        registerForDraggedTypes([
            .fileURL,
            NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerHoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerHoverChanged(false)
    }

    private static func normalizeNSURL(_ nsURL: NSURL) -> URL? {
        if nsURL.isFileReferenceURL(), let pathURL = nsURL.filePathURL {
            return pathURL
        }
        return (nsURL as URL).standardizedFileURL
    }

    private static func normalizeFileURL(_ url: URL) -> URL {
        let nsURL = url as NSURL
        if nsURL.isFileReferenceURL(), let pathURL = nsURL.filePathURL {
            return pathURL
        }
        return url.standardizedFileURL
    }

    static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        if let nsURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] {
            let fileURLs = nsURLs.compactMap(normalizeNSURL).filter(\.isFileURL)
            if !fileURLs.isEmpty { return fileURLs }
        }

        var collected: [URL] = []
        for item in pasteboard.pasteboardItems ?? [] {
            if let urlString = item.string(forType: .fileURL) {
                if let url = URL(string: urlString), url.isFileURL {
                    collected.append(normalizeFileURL(url))
                } else if urlString.hasPrefix("/") {
                    collected.append(URL(fileURLWithPath: urlString))
                }
            } else if let data = item.data(forType: .fileURL) {
                if let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    collected.append(normalizeFileURL(url))
                } else if let text = String(data: data, encoding: .utf8),
                          let url = URL(string: text), url.isFileURL {
                    collected.append(normalizeFileURL(url))
                }
            }
        }
        if !collected.isEmpty { return collected }

        if let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    static func modifierMode(from flags: NSEvent.ModifierFlags) -> DropModifierMode {
        if flags.contains(.option) { return .aggressive }
        if flags.contains(.shift) { return .highFidelity }
        return .standard
    }

    private func isSelfDrag(_ sender: NSDraggingInfo) -> Bool {
        if let sourceView = sender.draggingSource as? NSView, sourceView.window === self.window {
            return true
        }
        return false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isSelfDrag(sender) else { return [] }
        let urls = Self.extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        onDragSessionChanged(true)
        updateDragVisualState()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isSelfDrag(sender) else { return [] }
        updateDragVisualState()
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragSessionChanged(false)
        podState.isDropTargeted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !isSelfDrag(sender) && !Self.extractFileURLs(from: sender.draggingPasteboard).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !isSelfDrag(sender) else { return false }
        let urls = Self.extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let modifierMode = Self.modifierMode(from: NSEvent.modifierFlags)
        onFilesDropped(urls, modifierMode)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        onDragSessionChanged(false)
        podState.isDropTargeted = false
    }

    private func updateDragVisualState() {
        podState.isDropTargeted = true
        podState.activeModifierMode = Self.modifierMode(from: NSEvent.modifierFlags)
    }
}

private struct DropPodHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

private final class DropZoneNSPanel: NSPanel {
    var onKeyAction: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyAction?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyAction?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Panel Controller

@MainActor
final class DropZonePanelController {
    private let panel: DropZoneNSPanel
    private let model: AppModel
    private let podState = DropPodControllerState()

    private var globalDragMonitor: Any?
    private var globalMouseUpMonitor: Any?
    private var localMouseUpMonitor: Any?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var moveObserver: NSObjectProtocol?
    private var menuBeginObserver: NSObjectProtocol?
    private var menuEndObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()

    private var autoHideWorkItem: DispatchWorkItem?
    private var autoPeekWorkItem: DispatchWorkItem?
    private var deferredDragResetWorkItem: DispatchWorkItem?
    private var shakeDetector = FileDragShakeDetector()
    private var temporarilyShownForDrag = false
    private var temporarilyShownAtCursor = false
    private var dragInProgress = false
    private var isDragSessionInsideWindow = false
    private var isProgrammaticMove = false
    private var isAnimatingPresentation = false
    private var isUserDraggingWindow = false
    private var isTrackingMenu = false
    private var dropCountWhenShown = 0
    private var presentationGeneration = 0
    private var lastObservedDragChangeCount = NSPasteboard(name: .drag).changeCount
    private var activeFileDragChangeCount: Int?
    private var copiedShortcutNoticeTrigger = UUID()

    private var lastTargetPanelHeight: CGFloat = 178
    private let panelWidth: CGFloat = 316
    private let dragActiveHeight: CGFloat = 190
    private let minimumHeight: CGFloat = 112
    private let maximumHeight: CGFloat = 360
    private let floatingTopLeftDefaultsKey = "DropSqueeze.DropZoneFloatingTopLeft"

    init(model: AppModel) {
        self.model = model
        let initialSize = NSSize(width: panelWidth, height: 178)
        let panel = DropZoneNSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        podState.displayState = .hidden
        podState.isContentVisible = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false

        let dropZoneView = DropZoneView(
            model: model,
            podState: podState,
            onPreferredHeightChanged: { [weak self] height in
                DispatchQueue.main.async {
                    self?.updatePanelHeight(height)
                }
            },
            onDragOutCompleted: { [weak self] operation in
                self?.handleDragOutCompleted(operation: operation)
            },
            onPeekExpandRequested: { [weak self] in
                self?.expandFromPeek()
            },
            onClose: { [weak self] in
                self?.hideOrPeekFromCloseAction()
            }
        )
        let hostingView = NSHostingView(rootView: dropZoneView)
        hostingView.sizingOptions = []
        hostingView.unregisterDraggedTypes()
        let containerView = DropReceivingContainerView(
            hostedView: hostingView,
            podState: podState,
            onDragSessionChanged: { [weak self] inside in
                self?.handleDragSessionInsideWindowChanged(inside)
            },
            onFilesDropped: { [weak self] urls, modifierMode in
                self?.handleDroppedFiles(urls, modifierMode: modifierMode)
            },
            onPointerHoverChanged: { [weak self] hovering in
                self?.handlePointerHoverChanged(hovering)
            }
        )
        panel.contentView = containerView
        panel.onKeyAction = { [weak self] event in
            self?.handlePanelKeyEvent(event) ?? false
        }

        positionPanel(for: .expanded)
        wireModelAndSettings()
        installEventMonitors()
    }

    deinit {
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor) }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
        if let localMouseUpMonitor { NSEvent.removeMonitor(localMouseUpMonitor) }
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let menuBeginObserver { NotificationCenter.default.removeObserver(menuBeginObserver) }
        if let menuEndObserver { NotificationCenter.default.removeObserver(menuEndObserver) }
    }

    // MARK: - Public Lifecycle

    func restoreOnLaunch() {
        if model.settings.dropZoneAlwaysOnEdge,
           model.settings.dropZoneDockPosition != .floating,
           !model.settings.dropZonePinned {
            showAsPeekingIfEdgeDocked()
        } else {
            show()
        }
    }

    func showAsPeekingIfEdgeDocked() {
        guard model.settings.dropZoneAlwaysOnEdge,
              model.settings.dropZoneDockPosition != .floating else { return }
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        temporarilyShownForDrag = false
        temporarilyShownAtCursor = false
        transitionToPeekingAnimated(immediateIfHidden: true)
    }

    func show() {
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        temporarilyShownForDrag = false
        temporarilyShownAtCursor = false
        dragInProgress = false
        isDragSessionInsideWindow = false
        podState.isExternalFileDragActive = false
        podState.isDropTargeted = false
        presentExpandedAnimated()
        model.setDropZoneVisible(true)
    }

    func hide() {
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        temporarilyShownForDrag = false
        temporarilyShownAtCursor = false
        dragInProgress = false
        isDragSessionInsideWindow = false
        podState.isExternalFileDragActive = false
        podState.isDropTargeted = false
        podState.activeModifierMode = .standard
        model.setDropZoneVisible(false)

        if model.settings.dropZoneAlwaysOnEdge && model.settings.dropZoneDockPosition != .floating {
            transitionToPeekingAnimated(immediateIfHidden: false)
        } else {
            dismissPanelAnimated()
        }
    }

    private func hideOrPeekFromCloseAction() {
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        if model.settings.dropZoneAlwaysOnEdge && model.settings.dropZoneDockPosition != .floating {
            model.setDropZoneVisible(false)
            transitionToPeekingAnimated(immediateIfHidden: false)
        } else {
            hide()
        }
    }

    func stop() {
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor) }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
        if let localMouseUpMonitor { NSEvent.removeMonitor(localMouseUpMonitor) }
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        if let menuBeginObserver { NotificationCenter.default.removeObserver(menuBeginObserver) }
        if let menuEndObserver { NotificationCenter.default.removeObserver(menuEndObserver) }
        globalDragMonitor = nil
        globalMouseUpMonitor = nil
        localMouseUpMonitor = nil
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        moveObserver = nil
        menuBeginObserver = nil
        menuEndObserver = nil
    }

    // MARK: - Wiring

    private func wireModelAndSettings() {
        model.showDropZoneHandler = { [weak self] in self?.show() }
        model.hideDropZoneHandler = { [weak self] in self?.hide() }
        model.dropZoneIsPresentedProvider = { [weak self] in
            guard let self else { return false }
            return self.panel.isVisible && self.podState.displayState == .expanded
        }
        model.dropAcceptedHandler = { [weak self] in
            guard let self else { return }
            self.autoHideWorkItem?.cancel()
            self.autoPeekWorkItem?.cancel()
            self.deferredDragResetWorkItem?.cancel()
            self.activeFileDragChangeCount = nil
            self.dragInProgress = false
            self.isDragSessionInsideWindow = false
            self.podState.isExternalFileDragActive = false
            self.podState.isDropTargeted = false
            self.shakeDetector.reset()
        }

        model.settings.$dropZoneDockPosition
            .dropFirst()
            .sink { [weak self] position in
                guard let self else { return }
                self.temporarilyShownAtCursor = false
                if self.panel.isVisible {
                    self.repositionAnimated(for: position)
                } else {
                    self.positionPanel(for: self.podState.displayState == .peeking ? .peeking : .expanded)
                }
            }
            .store(in: &cancellables)

        model.settings.$dropZoneAlwaysOnEdge
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled,
                   !self.model.isDropZoneVisible,
                   self.model.settings.dropZoneDockPosition != .floating {
                    self.showAsPeekingIfEdgeDocked()
                } else if !enabled, self.podState.displayState == .peeking {
                    self.dismissPanelAnimated()
                }
            }
            .store(in: &cancellables)

        model.settings.$dropZonePinned
            .dropFirst()
            .sink { [weak self] pinned in
                guard let self else { return }
                if pinned {
                    self.autoHideWorkItem?.cancel()
                    self.autoPeekWorkItem?.cancel()
                } else {
                    self.scheduleIdleCollapseOrHide()
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(model.$isManualQueueRunning, model.$dropShelfItems)
            .dropFirst()
            .sink { [weak self] isRunning, shelfItems in
                guard let self else { return }
                if !isRunning && !shelfItems.isEmpty && !self.podState.isHovered {
                    self.scheduleIdleCollapseOrHide()
                }
            }
            .store(in: &cancellables)

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePanelDidMove()
            }
        }

        menuBeginObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isTrackingMenu = true
                self?.autoPeekWorkItem?.cancel()
                self?.autoHideWorkItem?.cancel()
            }
        }

        menuEndObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isTrackingMenu = false
                if self?.podState.isHovered == false {
                    self?.scheduleIdleCollapseOrHide()
                }
            }
        }
    }

    private func installEventMonitors() {
        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            DispatchQueue.main.async { self?.handleGlobalDrag() }
        }
        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
            DispatchQueue.main.async { self?.handleGlobalMouseUp() }
        }
        localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] event in
            DispatchQueue.main.async { self?.handleGlobalMouseUp() }
            return event
        }
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            DispatchQueue.main.async { self?.handleModifierFlags(event.modifierFlags) }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            DispatchQueue.main.async { self?.handleModifierFlags(event.modifierFlags) }
            return event
        }
    }

    // MARK: - Window Drag & Magnetic Snap

    private func handlePanelDidMove() {
        guard !isProgrammaticMove,
              !temporarilyShownAtCursor,
              podState.displayState == .expanded,
              panel.isVisible else { return }

        if NSEvent.pressedMouseButtons & 1 != 0 {
            isUserDraggingWindow = true
            autoHideWorkItem?.cancel()
            autoPeekWorkItem?.cancel()
            if let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
                let snap = DropZoneSnapLayout.snapTarget(for: panel.frame, in: screen.visibleFrame)
                let nextEdge: DropZoneDockPosition? = snap.position == .floating ? nil : snap.position
                if nextEdge != podState.snappingPreviewEdge {
                    podState.snappingPreviewEdge = nextEdge
                    if nextEdge != nil && model.settings.hapticFeedbackEnabled {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                }
            }
        } else if model.settings.dropZoneDockPosition == .floating {
            persistFloatingOrigin()
        }
    }

    private func finishUserWindowDragIfNeeded() {
        guard isUserDraggingWindow else { return }
        isUserDraggingWindow = false
        podState.snappingPreviewEdge = nil

        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let snap = DropZoneSnapLayout.snapTarget(for: panel.frame, in: screen.visibleFrame)
        model.settings.setDropZoneEdgeVerticalRatio(snap.verticalRatio)

        if snap.position == .floating {
            persistFloatingOrigin()
            if model.settings.dropZoneDockPosition != .floating {
                model.settings.setDropZoneDockPosition(.floating)
            }
        } else {
            let changedPosition = model.settings.dropZoneDockPosition != snap.position
            if changedPosition {
                model.settings.setDropZoneDockPosition(snap.position)
            } else {
                repositionAnimated(for: snap.position, on: screen)
            }
        }
        if model.settings.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    // MARK: - Hover & Peek Expand / Collapse

    private func handlePointerHoverChanged(_ hovering: Bool) {
        podState.isHovered = hovering
        if hovering {
            autoHideWorkItem?.cancel()
            autoPeekWorkItem?.cancel()
            if podState.displayState == .peeking {
                expandFromPeek()
            }
        } else if !isTrackingMenu && !isUserDraggingWindow {
            scheduleIdleCollapseOrHide()
        }
    }

    private func expandFromPeek() {
        guard podState.displayState == .peeking else { return }
        autoPeekWorkItem?.cancel()
        autoHideWorkItem?.cancel()
        presentExpandedAnimated()
    }

    private func scheduleIdleCollapseOrHide() {
        if temporarilyShownForDrag && !model.isDropZoneVisible && !model.settings.dropZonePinned {
            scheduleAutoHideIfTemporary(delay: 4.5)
            return
        }
        guard podState.displayState == .expanded,
              model.settings.dropZoneAlwaysOnEdge,
              model.settings.dropZoneDockPosition != .floating,
              !model.settings.dropZonePinned,
              !model.isProcessing,
              !model.isManualQueueRunning,
              !model.isRecompressingShelf,
              !dragInProgress,
              !isTrackingMenu,
              !isUserDraggingWindow else { return }

        autoPeekWorkItem?.cancel()
        let delay: TimeInterval = model.dropShelfItems.isEmpty ? 0.75 : 2.6
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.podState.displayState == .expanded,
                  !self.podState.isHovered,
                  !self.isTrackingMenu,
                  !self.isUserDraggingWindow,
                  !self.model.settings.dropZonePinned,
                  !self.model.isProcessing,
                  !self.model.isManualQueueRunning,
                  !self.model.isRecompressingShelf,
                  !self.dragInProgress,
                  self.model.settings.dropZoneAlwaysOnEdge,
                  self.model.settings.dropZoneDockPosition != .floating else { return }
            self.model.setDropZoneVisible(false)
            self.transitionToPeekingAnimated(immediateIfHidden: false)
        }
        autoPeekWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Keyboard Shortcuts Inside Panel

    private func handlePanelKeyEvent(_ event: NSEvent) -> Bool {
        guard podState.displayState == .expanded else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()

        if flags == .command {
            if key == "v" {
                model.pasteFromClipboardIntoDropZone()
                return true
            }
            if key == "c", !model.dropShelfItems.isEmpty {
                _ = model.copyOutputFilesToPasteboard(model.dropShelfItems)
                return true
            }
            if key == "z" {
                if model.canUndoAnyShelfReplace {
                    model.undoReplaceForShelf()
                    return true
                }
                if model.canUndoClipboardCompression {
                    model.undoClipboardCompression()
                    return true
                }
            }
            if event.keyCode == 36 || event.keyCode == 76, model.canReplaceAnyShelfItem {
                model.replaceOriginalForShelf()
                return true
            }
        }

        if flags.isEmpty {
            if event.keyCode == 53 { // Escape
                hideOrPeekFromCloseAction()
                return true
            }
            if event.keyCode == 49, // Space
               model.dropShelfItems.count == 1,
               let item = model.dropShelfItems.first,
               item.resolvedSourceURL != nil,
               item.kind == .imageFile || item.kind == .videoFile {
                model.requestComparison(for: item)
                return true
            }
            if key == "1" {
                model.applyScenarioAndRecompressIfNeeded(.balanced)
                return true
            }
            if key == "2" {
                model.applyScenarioAndRecompressIfNeeded(.messaging)
                return true
            }
            if key == "3" {
                model.applyScenarioAndRecompressIfNeeded(.highQuality)
                return true
            }
        }
        return false
    }

    // MARK: - Global Drag & Modifier Monitors

    private func handleModifierFlags(_ flags: NSEvent.ModifierFlags) {
        guard panel.isVisible || activeFileDragChangeCount != nil else { return }
        if flags.contains(.option) {
            podState.activeModifierMode = .aggressive
        } else if flags.contains(.shift) {
            podState.activeModifierMode = .highFidelity
        } else {
            podState.activeModifierMode = .standard
        }
    }

    private func handleGlobalDrag() {
        let dragPasteboard = NSPasteboard(name: .drag)
        if dragPasteboard.changeCount != lastObservedDragChangeCount {
            lastObservedDragChangeCount = dragPasteboard.changeCount
            if dragPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
                activeFileDragChangeCount = dragPasteboard.changeCount
            } else {
                activeFileDragChangeCount = nil
            }
            shakeDetector.reset()
        }
        guard activeFileDragChangeCount != nil else { return }

        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) else { return }

        handleModifierFlags(NSEvent.modifierFlags)
        deferredDragResetWorkItem?.cancel()

        if model.settings.dropZoneShakeToSummonEnabled,
           podState.displayState != .expanded,
           shakeDetector.record(x: pointer.x, timestamp: ProcessInfo.processInfo.systemUptime) {
            temporarilyShownForDrag = true
            temporarilyShownAtCursor = true
            dragInProgress = true
            dropCountWhenShown = model.dropRequestCount
            lastTargetPanelHeight = max(lastTargetPanelHeight, dragActiveHeight)
            podState.isExternalFileDragActive = true
            if model.settings.hapticFeedbackEnabled {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            presentExpandedAnimated(on: screen, nearCursor: pointer)
            return
        }

        let inEdgeHotzone = isPointerInEdgeHotzone(pointer, screen: screen, dockPosition: model.settings.dropZoneDockPosition)
        let nearVisiblePanel = panel.isVisible && panel.frame.insetBy(dx: -36, dy: -36).contains(pointer)
        guard inEdgeHotzone || nearVisiblePanel else { return }

        if podState.displayState != .expanded && !temporarilyShownForDrag {
            temporarilyShownForDrag = !model.isDropZoneVisible
            temporarilyShownAtCursor = false
            dragInProgress = true
            dropCountWhenShown = model.dropRequestCount
            lastTargetPanelHeight = max(lastTargetPanelHeight, dragActiveHeight)
            podState.isExternalFileDragActive = true
            presentExpandedAnimated(on: screen)
        } else {
            autoHideWorkItem?.cancel()
            autoPeekWorkItem?.cancel()
            dragInProgress = true
            podState.isExternalFileDragActive = true
        }
    }

    private func isPointerInEdgeHotzone(_ pointer: NSPoint, screen: NSScreen, dockPosition: DropZoneDockPosition) -> Bool {
        let visible = screen.visibleFrame
        switch dockPosition {
        case .topNotch, .floating:
            return pointer.y >= visible.maxY - 120 && abs(pointer.x - screen.frame.midX) <= 320
        case .leftEdge:
            return pointer.x <= visible.minX + 64
        case .rightEdge:
            return pointer.x >= visible.maxX - 64
        }
    }

    private func handleGlobalMouseUp() {
        finishUserWindowDragIfNeeded()
        activeFileDragChangeCount = nil
        shakeDetector.reset()

        guard !isDragSessionInsideWindow else { return }

        deferredDragResetWorkItem?.cancel()
        let resetWork = DispatchWorkItem { [weak self] in
            guard let self, !self.isDragSessionInsideWindow else { return }
            self.podState.isExternalFileDragActive = false
            self.podState.activeModifierMode = .standard
            if self.temporarilyShownForDrag && self.dragInProgress {
                self.dragInProgress = false
                self.scheduleAutoHideIfTemporary(delay: 1.0, onlyIfNoDropAccepted: true)
            }
        }
        deferredDragResetWorkItem = resetWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: resetWork)
    }

    private func handleDragSessionInsideWindowChanged(_ inside: Bool) {
        deferredDragResetWorkItem?.cancel()
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        isDragSessionInsideWindow = inside
        if inside {
            dragInProgress = true
            if podState.displayState == .peeking {
                expandFromPeek()
            }
        } else {
            dragInProgress = false
            podState.isExternalFileDragActive = false
            podState.activeModifierMode = .standard
            if temporarilyShownForDrag {
                scheduleAutoHideIfTemporary(delay: 1.0, onlyIfNoDropAccepted: true)
            } else {
                scheduleIdleCollapseOrHide()
            }
        }
    }

    private func handleDroppedFiles(_ urls: [URL], modifierMode: DropModifierMode) {
        deferredDragResetWorkItem?.cancel()
        autoHideWorkItem?.cancel()
        autoPeekWorkItem?.cancel()
        isDragSessionInsideWindow = false
        dragInProgress = false
        podState.isDropTargeted = false
        podState.isExternalFileDragActive = false
        podState.activeModifierMode = .standard
        model.processDroppedURLs(urls, modifierMode: modifierMode)
    }

    private func handleDragOutCompleted(operation: NSDragOperation) {
        guard operation != [] else { return }
        if model.settings.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if temporarilyShownForDrag {
            scheduleAutoHideIfTemporary(delay: 0.55)
        } else {
            scheduleIdleCollapseOrHide()
        }
    }

    private func scheduleAutoHideIfTemporary(delay: TimeInterval, onlyIfNoDropAccepted: Bool = false) {
        autoHideWorkItem?.cancel()
        guard temporarilyShownForDrag,
              !model.isDropZoneVisible,
              !model.settings.dropZonePinned else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.temporarilyShownForDrag,
                  !self.model.isDropZoneVisible,
                  !self.model.settings.dropZonePinned,
                  !self.model.isProcessing,
                  !self.model.isManualQueueRunning else { return }

            if onlyIfNoDropAccepted && self.model.dropRequestCount != self.dropCountWhenShown {
                return
            }
            if !onlyIfNoDropAccepted && (self.podState.isHovered || self.isTrackingMenu) {
                return
            }
            self.temporarilyShownForDrag = false
            self.temporarilyShownAtCursor = false
            self.dragInProgress = false
            if self.model.settings.dropZoneAlwaysOnEdge && self.model.settings.dropZoneDockPosition != .floating {
                self.transitionToPeekingAnimated(immediateIfHidden: false)
            } else {
                self.dismissPanelAnimated()
            }
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Animations & Frame Positioning

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func presentExpandedAnimated(on requestedScreen: NSScreen? = nil, nearCursor: NSPoint? = nil) {
        presentationGeneration += 1
        let generation = presentationGeneration
        isAnimatingPresentation = true

        let wasPeeking = (podState.displayState == .peeking)
        podState.displayState = .expanded

        let desiredHeight = temporarilyShownForDrag
            ? max(lastTargetPanelHeight, dragActiveHeight)
            : max(minimumHeight, lastTargetPanelHeight)
        let desiredSize = NSSize(width: panelWidth, height: desiredHeight)
        guard let target = expandedTargetFrame(size: desiredSize, on: requestedScreen, nearCursor: nearCursor) else {
            isAnimatingPresentation = false
            return
        }

        if temporarilyShownForDrag {
            // During active CoreDrag, keep panel frame stable for hit-testing and animate SwiftUI content inside.
            isProgrammaticMove = true
            panel.setFrame(target, display: true)
            isProgrammaticMove = false
            podState.isContentVisible = reduceMotion
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
            if !reduceMotion {
                withAnimation(DesignTokens.bouncySpring) {
                    podState.isContentVisible = true
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                self.isAnimatingPresentation = false
            }
            return
        }

        let startFrame: NSRect
        if wasPeeking {
            startFrame = panel.frame
        } else {
            var offsetFrame = target
            switch model.settings.dropZoneDockPosition {
            case .leftEdge where nearCursor == nil: offsetFrame.origin.x -= 18
            case .rightEdge where nearCursor == nil: offsetFrame.origin.x += 18
            default: offsetFrame.origin.y += 12
            }
            startFrame = offsetFrame
        }

        isProgrammaticMove = true
        panel.setFrame(startFrame, display: true)
        if !wasPeeking {
            panel.alphaValue = 0.0
        }
        panel.orderFrontRegardless()
        podState.isContentVisible = true

        if reduceMotion {
            panel.setFrame(target, display: true)
            panel.alphaValue = 1.0
            isProgrammaticMove = false
            isAnimatingPresentation = false
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = wasPeeking ? 0.24 : 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1.0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                self.isProgrammaticMove = false
                self.isAnimatingPresentation = false
            }
        }
    }

    private func transitionToPeekingAnimated(immediateIfHidden: Bool) {
        presentationGeneration += 1
        let generation = presentationGeneration
        guard let target = peekingTargetFrame() else { return }

        podState.isBatchExpanded = false
        podState.isHovered = false
        podState.isExternalFileDragActive = false
        podState.isDropTargeted = false

        if !panel.isVisible || immediateIfHidden || reduceMotion {
            podState.displayState = .peeking
            podState.isContentVisible = true
            isProgrammaticMove = true
            panel.setFrame(target, display: true)
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
            isProgrammaticMove = false
            isAnimatingPresentation = false
            return
        }

        isAnimatingPresentation = true
        podState.displayState = .peeking
        isProgrammaticMove = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1.0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                self.isProgrammaticMove = false
                self.isAnimatingPresentation = false
            }
        }
    }

    private func dismissPanelAnimated(completion: (() -> Void)? = nil) {
        presentationGeneration += 1
        let generation = presentationGeneration
        podState.displayState = .hidden
        podState.isContentVisible = false
        guard panel.isVisible else {
            panel.orderOut(nil)
            completion?()
            return
        }
        if reduceMotion {
            panel.orderOut(nil)
            completion?()
            return
        }
        isAnimatingPresentation = true
        var endFrame = panel.frame
        switch model.settings.dropZoneDockPosition {
        case .leftEdge where !temporarilyShownAtCursor:
            endFrame.origin.x -= 14
        case .rightEdge where !temporarilyShownAtCursor:
            endFrame.origin.x += 14
        default:
            endFrame.origin.y += 8
        }

        isProgrammaticMove = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(endFrame, display: true)
            panel.animator().alphaValue = 0.0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                self.isProgrammaticMove = false
                self.isAnimatingPresentation = false
                self.panel.orderOut(nil)
                completion?()
            }
        }
    }

    private func repositionAnimated(for position: DropZoneDockPosition, on screen: NSScreen? = nil) {
        let target: NSRect?
        if podState.displayState == .peeking {
            target = peekingTargetFrame(on: screen)
        } else {
            target = expandedTargetFrame(size: NSSize(width: panelWidth, height: max(minimumHeight, lastTargetPanelHeight)), on: screen)
        }
        guard let target else { return }
        isProgrammaticMove = true
        if reduceMotion {
            panel.setFrame(target, display: true)
            isProgrammaticMove = false
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.26
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.isProgrammaticMove = false
            }
        }
    }

    private func updatePanelHeight(_ preferredHeight: CGFloat) {
        guard podState.displayState == .expanded else { return }
        let targetHeight = min(maximumHeight, max(minimumHeight, ceil(preferredHeight)))
        let current = panel.frame
        let isActiveDrag = isDragSessionInsideWindow || dragInProgress || podState.isDropTargeted || podState.isExternalFileDragActive
        if isActiveDrag {
            guard targetHeight > current.height + 1.0 else { return }
        } else {
            guard abs(targetHeight - lastTargetPanelHeight) > 1.0 else { return }
        }
        lastTargetPanelHeight = targetHeight
        guard abs(targetHeight - current.height) > 1.0 else { return }

        var nextFrame = current
        let delta = targetHeight - current.height
        nextFrame.size = NSSize(width: panelWidth, height: targetHeight)

        switch model.settings.dropZoneDockPosition {
        case .topNotch, .floating:
            nextFrame.origin.y = current.maxY - targetHeight
        case .leftEdge, .rightEdge:
            nextFrame.origin.y = current.origin.y - delta / 2
            if let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
                let visible = screen.visibleFrame
                nextFrame.origin.y = min(visible.maxY - targetHeight - 10, max(visible.minY + 10, nextFrame.origin.y))
            }
        }

        if !panel.isVisible || isAnimatingPresentation || isActiveDrag || reduceMotion {
            isProgrammaticMove = true
            panel.setFrame(nextFrame, display: panel.isVisible)
            isProgrammaticMove = false
            return
        }

        isProgrammaticMove = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(nextFrame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.isProgrammaticMove = false
            }
        }
    }

    private func expandedTargetFrame(
        size: NSSize,
        on requestedScreen: NSScreen? = nil,
        nearCursor: NSPoint? = nil
    ) -> NSRect? {
        guard let screen = requestedScreen ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        let visible = screen.visibleFrame

        if let cursor = nearCursor {
            let inset = visible.insetBy(dx: 12, dy: 12)
            let x = min(inset.maxX - size.width, max(inset.minX, cursor.x - size.width / 2))
            let y = min(inset.maxY - size.height, max(inset.minY, cursor.y - size.height * 0.45))
            podState.isNotchAttached = false
            return NSRect(origin: NSPoint(x: x, y: y), size: size)
        }

        let hasNotch = screen.safeAreaInsets.top > 0
        podState.isNotchAttached = (model.settings.dropZoneDockPosition == .topNotch && hasNotch)
        return DropZoneSnapLayout.expandedFrame(
            size: size,
            position: model.settings.dropZoneDockPosition,
            verticalRatio: model.settings.dropZoneEdgeVerticalRatio,
            savedFloatingTopLeft: loadFloatingTopLeft(),
            visibleFrame: visible,
            screenFrame: screen.frame,
            hasNotch: hasNotch
        )
    }

    private func peekingTargetFrame(on requestedScreen: NSScreen? = nil) -> NSRect? {
        guard let screen = requestedScreen ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        let hasNotch = screen.safeAreaInsets.top > 0
        podState.isNotchAttached = (model.settings.dropZoneDockPosition == .topNotch && hasNotch)
        return DropZoneSnapLayout.peekingFrame(
            position: model.settings.dropZoneDockPosition,
            verticalRatio: model.settings.dropZoneEdgeVerticalRatio,
            visibleFrame: screen.visibleFrame,
            screenFrame: screen.frame,
            hasNotch: hasNotch
        )
    }

    private func persistFloatingOrigin() {
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        UserDefaults.standard.set(NSStringFromPoint(topLeft), forKey: floatingTopLeftDefaultsKey)
    }

    private func loadFloatingTopLeft() -> NSPoint? {
        guard let raw = UserDefaults.standard.string(forKey: floatingTopLeftDefaultsKey) else { return nil }
        return NSPointFromString(raw)
    }

    private func positionPanel(for state: DropZoneDisplayState, on requestedScreen: NSScreen? = nil) {
        let target: NSRect?
        if state == .peeking {
            target = peekingTargetFrame(on: requestedScreen)
        } else {
            target = expandedTargetFrame(size: panel.frame.size, on: requestedScreen)
        }
        guard let target else { return }
        isProgrammaticMove = true
        panel.setFrame(target, display: false)
        isProgrammaticMove = false
    }
}

// MARK: - Adaptive Drop Zone View

struct DropZoneView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings: RulesSettings
    @ObservedObject private var purchaseManager: PurchaseManager
    @ObservedObject private var podState: DropPodControllerState
    @ObservedObject private var l10n = LocalizationManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modeNamespace

    let onPreferredHeightChanged: ((CGFloat) -> Void)?
    let onDragOutCompleted: ((NSDragOperation) -> Void)?
    let onPeekExpandRequested: (() -> Void)?
    let onClose: () -> Void

    @State private var isDropWellHovered = false
    @State private var copiedShelfNotice = false
    @State private var isCardHovered = false

    init(
        model: AppModel,
        podState: DropPodControllerState? = nil,
        onPreferredHeightChanged: ((CGFloat) -> Void)? = nil,
        onDragOutCompleted: ((NSDragOperation) -> Void)? = nil,
        onPeekExpandRequested: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self._settings = ObservedObject(wrappedValue: model.settings)
        self._purchaseManager = ObservedObject(wrappedValue: model.purchaseManager)
        self._podState = ObservedObject(wrappedValue: podState ?? DropPodControllerState())
        self.onPreferredHeightChanged = onPreferredHeightChanged
        self.onDragOutCompleted = onDragOutCompleted
        self.onPeekExpandRequested = onPeekExpandRequested
        self.onClose = onClose
    }

    private enum PodMode {
        case standby
        case dragActive
        case processing
        case resultSingle
        case resultBatch
    }

    private var activeMode: PodMode {
        if podState.isDropTargeted || podState.isExternalFileDragActive {
            return .dragActive
        }
        if model.isProcessing || model.isManualQueueRunning {
            return .processing
        }
        if model.dropShelfItems.count >= 2 {
            return .resultBatch
        }
        if model.dropShelfItems.count == 1 {
            return .resultSingle
        }
        return .standby
    }

    private var activeAccentColor: Color {
        if activeMode == .dragActive {
            switch podState.activeModifierMode {
            case .aggressive: return .orange
            case .highFidelity: return DesignTokens.emerald
            case .standard: return .accentColor
            }
        }
        if let edge = podState.snappingPreviewEdge, edge != .floating {
            return .accentColor
        }
        return .accentColor
    }

    var body: some View {
        Group {
            if podState.displayState == .peeking {
                edgePeekPillView
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else {
                expandedPodBody
                    .scaleEffect(podState.isContentVisible || reduceMotion ? 1.0 : 0.94)
                    .opacity(podState.isContentVisible || reduceMotion ? 1.0 : 0.0)
                    .animation(reduceMotion ? nil : DesignTokens.bouncySpring, value: podState.isContentVisible)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("DropSqueeze 文件压缩区，拖入图片、GIF、PDF、MOV、MP4 或 M4V"))
    }

    // MARK: - Peeking Pill

    @ViewBuilder
    private var edgePeekPillView: some View {
        let hasResults = !model.dropShelfItems.isEmpty
        let totalSavedPercent = model.dropShelfSavingPercent
        let dock = settings.dropZoneDockPosition

        Group {
            if dock == .leftEdge || dock == .rightEdge {
                HStack(spacing: 0) {
                    if dock == .rightEdge { Spacer(minLength: 0) }
                    VStack(spacing: 5) {
                        if hasResults {
                            Circle()
                                .fill(DesignTokens.emerald)
                                .frame(width: 5, height: 5)
                        }
                        Capsule()
                            .fill(Color.primary.opacity(0.42))
                            .frame(width: 3, height: hasResults ? 28 : 34)
                    }
                    .frame(width: 11, height: 64)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(DesignTokens.panelTopBorder.opacity(0.8), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.24), radius: 5, y: 2)
                    if dock == .leftEdge { Spacer(minLength: 0) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(hasResults ? DesignTokens.emerald : .secondary)
                    if hasResults && totalSavedPercent > 0 {
                        Text("−\(totalSavedPercent)%")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(DesignTokens.emerald)
                    } else {
                        Text(L10n.tr("压缩舱"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 22)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(DesignTokens.panelTopBorder.opacity(0.78), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.22), radius: 5, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
        }
        .onTapGesture {
            onPeekExpandRequested?()
        }
        .help(L10n.tr("悬停或点击展开压缩舱"))
    }

    // MARK: - Expanded Pod Body

    private var expandedPodBody: some View {
        VStack(spacing: 8) {
            Capsule()
                .fill(
                    podState.snappingPreviewEdge != nil
                        ? Color.accentColor
                        : Color.primary.opacity(0.18)
                )
                .frame(width: podState.snappingPreviewEdge != nil ? 38 : 28, height: 3)
                .padding(.top, 2)
                .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: podState.snappingPreviewEdge)

            headerBar

            Group {
                switch activeMode {
                case .standby:
                    standbyDropWell
                    if let notice = model.dropZoneNotice, !notice.isEmpty {
                        standbyNoticeBanner(notice)
                    }
                    inlineModeStrip
                case .dragActive:
                    dragActiveWell
                case .processing:
                    processingSection
                case .resultSingle:
                    if let item = model.dropShelfItems.first {
                        singleResultShelf(item)
                    }
                case .resultBatch:
                    batchResultShelf
                }
            }
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97)),
                        removal: .opacity
                    )
            )
        }
        .padding(.horizontal, 13)
        .padding(.top, 5)
        .padding(.bottom, 11)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay {
                    if activeMode == .dragActive {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                RadialGradient(
                                    colors: [activeAccentColor.opacity(0.22), activeAccentColor.opacity(0.05)],
                                    center: .center,
                                    startRadius: 12,
                                    endRadius: 210
                                )
                            )
                    }
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            (activeMode == .dragActive || podState.snappingPreviewEdge != nil)
                                ? activeAccentColor
                                : DesignTokens.panelTopBorder,
                            (activeMode == .dragActive || podState.snappingPreviewEdge != nil)
                                ? activeAccentColor.opacity(0.55)
                                : DesignTokens.panelBottomBorder
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: (activeMode == .dragActive || podState.snappingPreviewEdge != nil) ? 1.75 : 1
                )
        }
        .contextMenu {
            ForEach(DropZoneDockPosition.allCases) { position in
                Button {
                    settings.setDropZoneDockPosition(position)
                } label: {
                    Label(L10n.tr(position.title), systemImage: position.systemImage)
                }
            }
            Divider()
            Toggle(isOn: Binding(
                get: { settings.dropZoneAlwaysOnEdge },
                set: { settings.setDropZoneAlwaysOnEdge($0) }
            )) {
                Text(L10n.tr("停靠边缘时自动收起"))
            }
            Toggle(isOn: Binding(
                get: { settings.replaceOriginalByDefault },
                set: { settings.setReplaceOriginalByDefault($0) }
            )) {
                Text(L10n.tr("压缩后直接替换原文件"))
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(key: DropPodHeightPreferenceKey.self, value: proxy.size.height)
            }
        }
        .onPreferenceChange(DropPodHeightPreferenceKey.self) { height in
            if podState.displayState == .expanded {
                onPreferredHeightChanged?(height)
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: podState.isDropTargeted)
        .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: podState.activeModifierMode)
        .animation(reduceMotion ? nil : DesignTokens.smoothSpring, value: activeModeTitleKey)
        .animation(reduceMotion ? nil : DesignTokens.smoothSpring, value: podState.isBatchExpanded)
    }

    private var activeModeTitleKey: String {
        switch activeMode {
        case .standby: return "standby"
        case .dragActive: return "drag"
        case .processing: return "processing"
        case .resultSingle: return "single-\(model.dropShelfItems.first?.id.uuidString ?? "")"
        case .resultBatch: return "batch-\(model.dropShelfItems.count)-\(podState.isBatchExpanded)"
        }
    }

    // MARK: - Header Bar

    @ViewBuilder
    private var headerBar: some View {
        HStack(spacing: 6) {
            headerLeadingIcon
            headerTitleView
            Spacer(minLength: 4)

            if settings.dropZoneAlwaysOnEdge && settings.dropZoneDockPosition != .floating {
                pinButton
            }
            closeButton
        }
    }

    @ViewBuilder
    private var headerLeadingIcon: some View {
        switch activeMode {
        case .processing:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 18, height: 18)
        case .dragActive:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(activeAccentColor)
                .frame(width: 18, height: 18)
        case .resultSingle, .resultBatch:
            if model.isRecompressingShelf {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 18, height: 18)
            } else {
                ZStack {
                    Circle()
                        .fill(DesignTokens.emerald.opacity(0.18))
                        .frame(width: 18, height: 18)
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(DesignTokens.emerald)
                }
            }
        case .standby:
            AppBrandIcon(size: 18)
        }
    }

    @ViewBuilder
    private var headerTitleView: some View {
        switch activeMode {
        case .standby:
            Text(L10n.tr("压缩舱"))
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        case .dragActive:
            Text(dragHeaderTitle)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(activeAccentColor)
                .lineLimit(1)
        case .processing:
            HStack(spacing: 5) {
                Text(L10n.tr("正在压缩…"))
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                if model.queuedFileCount > 0 {
                    Text("+\(model.queuedFileCount)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
            }
        case .resultSingle:
            if model.isRecompressingShelf {
                Text(L10n.tr("正在切换模式重压…"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let item = model.dropShelfItems.first {
                let isReplaced = model.replacedShelfItemIDs.contains(item.id)
                HStack(spacing: 5) {
                    Text(item.savedBytes > 0 ? L10n.tr("已省 %@", model.formattedSize(item.savedBytes)) : L10n.tr("处理完成"))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isReplaced {
                        Text(L10n.tr("已替换原文件"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(DesignTokens.emerald)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(DesignTokens.emerald.opacity(0.14), in: Capsule())
                    }
                }
            }
        case .resultBatch:
            if model.isRecompressingShelf {
                Text(L10n.tr("正在切换模式重压…"))
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                let count = model.dropShelfItems.count
                let saved = model.dropShelfTotalSavedBytes
                Text(saved > 0 ? L10n.tr("%d 个文件 · 已省 %@", count, model.formattedSize(saved)) : L10n.tr("%d 个文件已就绪", count))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
    }

    private var dragHeaderTitle: String {
        switch podState.activeModifierMode {
        case .aggressive: return L10n.tr("松开以极限压缩")
        case .highFidelity: return L10n.tr("松开以高保真压缩")
        case .standard: return L10n.tr("松开立即压缩")
        }
    }

    private var pinButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                settings.setDropZonePinned(!settings.dropZonePinned)
            }
        } label: {
            Image(systemName: settings.dropZonePinned ? "pin.fill" : "pin")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(settings.dropZonePinned ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.iconCircle(size: 20))
        .help(settings.dropZonePinned ? L10n.tr("取消固定，移开鼠标自动贴边") : L10n.tr("保持展开，不自动贴边"))
        .accessibilityLabel(settings.dropZonePinned ? L10n.tr("取消固定，移开鼠标自动贴边") : L10n.tr("保持展开，不自动贴边"))
    }

    private var closeButton: some View {
        let shortcutHint = settings.toggleDropZoneShortcut?.displayString ?? "⌥⇧D"
        return Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .bold))
        }
        .buttonStyle(.iconCircle(size: 20))
        .help(L10n.tr("隐藏压缩舱 (Esc / %@)", shortcutHint))
        .accessibilityLabel(L10n.tr("隐藏压缩舱"))
    }

    // MARK: - Inline 4-Slot Mode Strip

    private var inlineModeStrip: some View {
        let quickScenarios: [(CompressionScenario, String)] = [
            (.balanced, L10n.tr("均衡")),
            (.messaging, L10n.tr("更小")),
            (.highQuality, L10n.tr("高画质"))
        ]
        let isQuickSelected = quickScenarios.contains { settings.activeScenario == $0.0 }
        let moreTitle = isQuickSelected ? L10n.tr("更多") : settings.activeScenarioDisplayTitle

        return HStack(spacing: 3) {
            ForEach(quickScenarios, id: \.0) { scenario, label in
                let isSelected = settings.activeScenario == scenario
                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                        model.applyScenarioAndRecompressIfNeeded(scenario)
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(DesignTokens.cardElevatedFill)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(DesignTokens.panelTopBorder.opacity(0.65), lineWidth: 0.75)
                                    )
                                    .shadow(color: Color.black.opacity(0.12), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "podModeSelection", in: modeNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }

            Menu {
                ForEach(CompressionScenario.allCases.filter {
                    $0 != .balanced && $0 != .messaging && $0 != .highQuality
                }) { scenario in
                    Button {
                        model.applyScenarioAndRecompressIfNeeded(scenario)
                    } label: {
                        HStack {
                            Text(scenario.requiredProFeature == nil
                                ? L10n.tr(scenario.title)
                                : "\(L10n.tr(scenario.title)) · Pro")
                            if settings.activeScenario == scenario {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                if !settings.savedProfiles.isEmpty {
                    Divider()
                    ForEach(settings.savedProfiles) { profile in
                        Button {
                            model.applySavedProfileAndRecompressIfNeeded(profile)
                        } label: {
                            HStack {
                                Text(profile.name)
                                if settings.activeSavedProfile?.id == profile.id {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Divider()

                Button {
                    model.toggleVideoAudioAndRecompressIfNeeded()
                } label: {
                    HStack {
                        Text(L10n.tr("视频移除音轨（静音）"))
                        if !settings.videoIncludesAudio {
                            Spacer()
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Button {
                    model.toggleStripMetadataAndRecompressIfNeeded()
                } label: {
                    HStack {
                        Text(L10n.tr("移除隐私元数据 (EXIF/GPS)"))
                        if settings.stripImageMetadata {
                            Spacer()
                            Image(systemName: "checkmark")
                        }
                    }
                }
            } label: {
                HStack(spacing: 2.5) {
                    Text(moreTitle)
                        .font(.system(size: 10.5, weight: !isQuickSelected ? .semibold : .medium))
                        .foregroundStyle(!isQuickSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .padding(.horizontal, 4)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .background {
                    if !isQuickSelected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(DesignTokens.cardElevatedFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(DesignTokens.panelTopBorder.opacity(0.65), lineWidth: 0.75)
                            )
                            .shadow(color: Color.black.opacity(0.12), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "podModeSelection", in: modeNamespace)
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
        .padding(3)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
        .disabled(model.isRecompressingShelf || model.isManualQueueRunning)
    }

    // MARK: - State A: Standby Drop Well

    private var standbyDropWell: some View {
        Button {
            model.chooseFilesForDropZone()
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(isDropWellHovered ? 0.18 : 0.11))
                        .frame(width: 28, height: 28)
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                Text(L10n.tr("拖入文件、点击选择或 ⌘V"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(L10n.tr("图片 · 视频 · GIF · PDF · SVG"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .padding(.horizontal, 12)
            .background(
                isDropWellHovered ? DesignTokens.cardHoverFill : DesignTokens.cardFill,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDropWellHovered ? Color.accentColor.opacity(0.45) : DesignTokens.cardBorder,
                        style: StrokeStyle(lineWidth: 1, dash: [5, 3])
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                isDropWellHovered = hovering
            }
        }
    }

    private func standbyNoticeBanner(_ notice: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
            Text(notice)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.25), lineWidth: 0.75)
        )
    }

    // MARK: - State B: Drag Active

    private var dragActiveWell: some View {
        VStack(spacing: 6) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(activeAccentColor)

            Text(dragWellPrimaryPrompt)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(activeAccentColor)
                .lineLimit(1)

            Text(L10n.tr("按住 ⌥ 极限压缩 · ⇧ 高保真"))
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 12)
        .background(
            activeAccentColor.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    activeAccentColor.opacity(0.85),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
        .scaleEffect(podState.isDropTargeted ? 1.015 : 1.0)
    }

    private var dragWellPrimaryPrompt: String {
        switch podState.activeModifierMode {
        case .aggressive:
            return L10n.tr("松开以极限体积压缩")
        case .highFidelity:
            return L10n.tr("松开以高保真画质压缩")
        case .standard:
            return L10n.tr("松开按「%@」压缩", settings.activeScenarioDisplayTitle)
        }
    }

    // MARK: - State C: Processing

    @ViewBuilder
    private var processingSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ShelfThumbnailView(
                    url: model.activeProcessingThumbnailURL,
                    kind: processingKind,
                    size: 36,
                    cornerRadius: 8
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.currentFileName ?? L10n.tr("正在准备队列…"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(model.statusMessage)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let progress = model.currentProgress {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }
            }

            HStack(spacing: 8) {
                if let progress = model.currentProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: progress)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                if model.isManualQueueRunning {
                    Button {
                        model.stopManualQueue()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .buttonStyle(.iconCircle(size: 20, destructive: true))
                    .help(L10n.tr("停止队列"))
                }
            }
        }
    }

    private var processingKind: HistoryItem.Kind {
        guard let ext = model.activeProcessingThumbnailURL?.pathExtension.lowercased() else { return .imageFile }
        if ["mov", "mp4", "m4v"].contains(ext) { return .videoFile }
        if ext == "pdf" { return .pdfFile }
        return .imageFile
    }

    // MARK: - State D1: Single Result Shelf

    @ViewBuilder
    private func singleResultShelf(_ item: HistoryItem) -> some View {
        let outputURL = item.resolvedOutputURL
        let dragURLs = outputURL.map { [$0] } ?? []
        let percent = model.savingPercent(for: item)
        let isReplaced = model.replacedShelfItemIDs.contains(item.id)
        let canUndo = model.canUndoReplace(item)

        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ShelfThumbnailView(
                    url: outputURL,
                    kind: item.kind,
                    size: 42,
                    cornerRadius: 9,
                    refreshToken: item.resultBytes
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(outputURL?.lastPathComponent ?? item.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 5) {
                        Text("\(model.formattedSize(item.originalBytes)) → \(model.formattedSize(item.resultBytes))")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if percent > 0 {
                            Text("-\(percent)%")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(DesignTokens.emerald)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(DesignTokens.emerald.opacity(0.14), in: Capsule())
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isCardHovered ? Color.accentColor : Color.secondary.opacity(0.55))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isCardHovered ? DesignTokens.cardHoverFill : DesignTokens.cardElevatedFill,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isCardHovered ? DesignTokens.cardHoverBorder : DesignTokens.cardBorder,
                        lineWidth: 0.75
                    )
            )
            .overlay {
                if model.isRecompressingShelf {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(.ultraThinMaterial.opacity(0.65))
                        .overlay(ProgressView().controlSize(.small))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                NativeFileDragOverlay(
                    urls: dragURLs,
                    onDragEnded: { operation in
                        onDragOutCompleted?(operation)
                    }
                )
            }
            .onHover { hovering in
                isCardHovered = hovering
            }
            .help(L10n.tr("按住直接拖放"))

            inlineModeStrip

            HStack(spacing: 5) {
                Button {
                    if model.copyOutputFilesToPasteboard([item]) {
                        flashCopiedNotice()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedShelfNotice ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .semibold))
                        Text(copiedShelfNotice ? L10n.tr("已复制") : L10n.tr("复制"))
                    }
                }
                .buttonStyle(.softSurface(prominent: copiedShelfNotice, tint: DesignTokens.emerald, size: .mini))
                .help(L10n.tr("复制压缩结果 (⌘C)"))

                if isReplaced && canUndo {
                    Button {
                        model.undoReplaceForShelf()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 9, weight: .semibold))
                            Text(L10n.tr("撤销替换"))
                        }
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("恢复原始文件 (⌘Z)"))
                } else if model.canReplaceOriginal(item) {
                    Button {
                        model.replaceOriginalForShelf()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9, weight: .semibold))
                            Text(L10n.tr("替换原文件"))
                        }
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("用压缩结果替换原文件，支持 ⌘Z 撤销 (⌘↩)"))
                }

                Spacer(minLength: 2)

                Button {
                    model.revealOutputFiles([item])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(.iconCircle(size: 21))
                .help(L10n.tr("在 Finder 中显示"))

                singleResultMoreMenu(item)

                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                        model.clearDropShelf()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.iconCircle(size: 21))
                .help(L10n.tr("清除结果"))
            }
        }
    }

    @ViewBuilder
    private func singleResultMoreMenu(_ item: HistoryItem) -> some View {
        let canCompare = item.resolvedSourceURL != nil && (item.kind == .imageFile || item.kind == .videoFile)
        let canAdjust = model.canQuickAdjust(item)
        let recognizedText = model.latestRecognizedText

        Menu {
            if canCompare {
                Button(L10n.tr("对比画质 (Space)")) {
                    model.requestComparison(for: item)
                }
            }
            if canAdjust {
                Button(L10n.tr("缩小尺寸 50%")) {
                    model.downscaleShelfItem(item)
                }
            }
            if let recognizedText, !recognizedText.isEmpty {
                Button(L10n.tr("提取文字")) {
                    model.copyLatestRecognizedText()
                    flashCopiedNotice()
                }
            }
            Button(L10n.tr("打开压缩结果")) {
                model.openOutput(for: item)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 21, height: 21)
                .background(DesignTokens.controlFill.opacity(0.75), in: Circle())
                .overlay(Circle().strokeBorder(DesignTokens.cardBorder.opacity(0.6), lineWidth: 0.75))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 21, height: 21)
        .help(L10n.tr("更多操作"))
    }

    // MARK: - State D2: Batch Result Shelf

    private var batchResultShelf: some View {
        let count = model.dropShelfItems.count
        let percent = model.dropShelfSavingPercent
        let validURLs = model.dropShelfValidOutputURLs

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    StackedThumbnailsView(items: model.dropShelfItems, size: 38)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("%d 个已压缩文件", count))
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text("\(model.formattedSize(model.dropShelfTotalOriginalBytes)) → \(model.formattedSize(model.dropShelfTotalResultBytes))")
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if percent > 0 {
                                Text("-\(percent)%")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundStyle(DesignTokens.emerald)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(DesignTokens.emerald.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
                .overlay {
                    NativeFileDragOverlay(
                        urls: validURLs,
                        onDragEnded: { operation in
                            onDragOutCompleted?(operation)
                        }
                    )
                }

                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                        podState.isBatchExpanded.toggle()
                    }
                } label: {
                    Image(systemName: podState.isBatchExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                }
                .buttonStyle(.iconCircle(size: 22))
                .help(podState.isBatchExpanded ? L10n.tr("收起列表") : L10n.tr("展开列表"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(DesignTokens.cardElevatedFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
            )
            .overlay {
                if model.isRecompressingShelf {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(.ultraThinMaterial.opacity(0.65))
                        .overlay(ProgressView().controlSize(.small))
                }
            }

            if podState.isBatchExpanded {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.dropShelfItems) { item in
                            batchItemRow(item)
                        }
                    }
                }
                .frame(maxHeight: 116)
            }

            inlineModeStrip

            HStack(spacing: 5) {
                Button {
                    if model.copyOutputFilesToPasteboard(model.dropShelfItems) {
                        flashCopiedNotice()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedShelfNotice ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .semibold))
                        Text(copiedShelfNotice ? L10n.tr("已复制") : L10n.tr("复制全部"))
                    }
                }
                .buttonStyle(.softSurface(prominent: copiedShelfNotice, tint: DesignTokens.emerald, size: .mini))

                if model.canUndoAnyShelfReplace && !model.canReplaceAnyShelfItem {
                    Button(L10n.tr("撤销替换")) {
                        model.undoReplaceForShelf()
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("恢复原始文件 (⌘Z)"))
                } else if model.canReplaceAnyShelfItem {
                    Button(L10n.tr("替换原文件")) {
                        model.replaceOriginalForShelf()
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("用压缩结果替换原文件，支持 ⌘Z 撤销 (⌘↩)"))
                }

                Spacer(minLength: 2)

                Button {
                    model.revealOutputFiles(model.dropShelfItems)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(.iconCircle(size: 21))
                .help(L10n.tr("在 Finder 中显示"))

                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                        podState.isBatchExpanded = false
                        model.clearDropShelf()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.iconCircle(size: 21))
                .help(L10n.tr("清除结果"))
            }
        }
    }

    private func batchItemRow(_ item: HistoryItem) -> some View {
        let outputURL = item.resolvedOutputURL
        let dragURLs = outputURL.map { [$0] } ?? []
        let percent = model.savingPercent(for: item)

        return HStack(spacing: 6) {
            HStack(spacing: 7) {
                ShelfThumbnailView(
                    url: outputURL,
                    kind: item.kind,
                    size: 24,
                    cornerRadius: 6,
                    showBadge: false,
                    refreshToken: item.resultBytes
                )
                Text(outputURL?.lastPathComponent ?? item.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(model.formattedSize(item.resultBytes))
                    .font(.system(size: 10, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if percent > 0 {
                    Text("-\(percent)%")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.emerald)
                }
            }
            .contentShape(Rectangle())
            .overlay {
                NativeFileDragOverlay(
                    urls: dragURLs,
                    onDragEnded: { operation in
                        onDragOutCompleted?(operation)
                    }
                )
            }

            Button {
                withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                    model.removeDropShelfItem(item)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.iconCircle(size: 18))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.5)
        )
    }

    // MARK: - Helpers

    private func flashCopiedNotice() {
        withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
            copiedShelfNotice = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(reduceMotion ? nil : DesignTokens.quickSpring) {
                copiedShelfNotice = false
            }
        }
    }
}
