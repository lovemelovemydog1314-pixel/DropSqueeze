import AppKit
import Combine
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Pod State & Height Preference

@MainActor
final class DropPodControllerState: ObservableObject {
    @Published var isExternalFileDragActive = false
    @Published var isDropTargeted = false
    @Published var targetedSlot: DropPresetSlot?
    @Published var activeModifierMode: DropModifierMode = .standard
    @Published var isHovered = false
    @Published var isNotchAttached = false
    @Published var isBatchExpanded = false
}

final class DropReceivingContainerView: NSView {
    private let podState: DropPodControllerState
    private let hapticsEnabled: () -> Bool
    private let onDragSessionChanged: (Bool) -> Void
    private let onFilesDropped: ([URL], DropPresetSlot?, DropModifierMode) -> Void

    init(
        hostedView: NSView,
        podState: DropPodControllerState,
        hapticsEnabled: @escaping () -> Bool,
        onDragSessionChanged: @escaping (Bool) -> Void,
        onFilesDropped: @escaping ([URL], DropPresetSlot?, DropModifierMode) -> Void
    ) {
        self.podState = podState
        self.hapticsEnabled = hapticsEnabled
        self.onDragSessionChanged = onDragSessionChanged
        self.onFilesDropped = onFilesDropped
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

    static func quickSlot(at localPoint: NSPoint, in bounds: NSRect, slotsVisible: Bool) -> DropPresetSlot? {
        guard slotsVisible, localPoint.y >= 4, localPoint.y <= 58 else { return nil }
        let horizontalInset: CGFloat = 14
        let usableWidth = bounds.width - horizontalInset * 2
        guard usableWidth > 0,
              localPoint.x >= horizontalInset,
              localPoint.x <= bounds.width - horizontalInset else {
            return nil
        }
        let fraction = (localPoint.x - horizontalInset) / usableWidth
        if fraction < 1.0 / 3.0 { return .chatCompact }
        if fraction < 2.0 / 3.0 { return .webWebP }
        return .mutedVideo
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
        let types = (sender.draggingPasteboard.types ?? []).map(\.rawValue).joined(separator: ",")
        guard !isSelfDrag(sender) else {
            NSLog("[DropZone] draggingEntered ignored self-drag types=%@", types)
            return []
        }
        let urls = Self.extractFileURLs(from: sender.draggingPasteboard)
        NSLog("[DropZone] draggingEntered urls=%d types=%@", urls.count, types)
        guard !urls.isEmpty else { return [] }
        onDragSessionChanged(true)
        updateDragVisualState(with: sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isSelfDrag(sender) else { return [] }
        updateDragVisualState(with: sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        NSLog("[DropZone] draggingExited")
        onDragSessionChanged(false)
        podState.isDropTargeted = false
        podState.targetedSlot = nil
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let ok = !isSelfDrag(sender) && !Self.extractFileURLs(from: sender.draggingPasteboard).isEmpty
        NSLog("[DropZone] prepareForDragOperation -> %@", ok ? "true" : "false")
        return ok
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !isSelfDrag(sender) else {
            NSLog("[DropZone] performDragOperation rejected self-drag")
            return false
        }
        let urls = Self.extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else {
            let types = (sender.draggingPasteboard.types ?? []).map(\.rawValue).joined(separator: ",")
            NSLog("[DropZone] performDragOperation empty urls types=%@", types)
            return false
        }
        let localPoint = convert(sender.draggingLocation, from: nil)
        let slotsVisible = podState.isDropTargeted || podState.isExternalFileDragActive
        let slot = Self.quickSlot(at: localPoint, in: bounds, slotsVisible: slotsVisible)
        let modifierMode = Self.modifierMode(from: NSEvent.modifierFlags)
        NSLog("[DropZone] performDragOperation urls=%@ slot=%@ modifier=%@",
              urls.map(\.path).joined(separator: ", "),
              slot?.rawValue ?? "none",
              String(describing: modifierMode))
        onFilesDropped(urls, slot, modifierMode)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        NSLog("[DropZone] concludeDragOperation")
        onDragSessionChanged(false)
        podState.isDropTargeted = false
        podState.targetedSlot = nil
    }

    private func updateDragVisualState(with sender: NSDraggingInfo) {
        podState.isDropTargeted = true
        podState.activeModifierMode = Self.modifierMode(from: NSEvent.modifierFlags)
        let localPoint = convert(sender.draggingLocation, from: nil)
        let slotsVisible = podState.isDropTargeted || podState.isExternalFileDragActive
        let nextSlot = Self.quickSlot(at: localPoint, in: bounds, slotsVisible: slotsVisible)
        if nextSlot != podState.targetedSlot {
            if nextSlot != nil && hapticsEnabled() {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            podState.targetedSlot = nextSlot
        }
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
    var onPasteCommand: (() -> Void)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "v" {
            onPasteCommand?()
            return true
        }
        return super.performKeyEquivalent(with: event)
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
    private var cancellables = Set<AnyCancellable>()

    private var autoHideWorkItem: DispatchWorkItem?
    private var deferredDragResetWorkItem: DispatchWorkItem?
    private var shakeDetector = FileDragShakeDetector()
    private var temporarilyShownForDrag = false
    private var temporarilyShownAtCursor = false
    private var dragInProgress = false
    private var isDragSessionInsideWindow = false
    private var isProgrammaticMove = false
    private var isAnimatingPresentation = false
    private var dropCountWhenShown = 0
    private var presentationGeneration = 0
    private var lastObservedDragChangeCount = NSPasteboard(name: .drag).changeCount
    private var activeFileDragChangeCount: Int?

    private var lastTargetPanelHeight: CGFloat = 174
    private let panelWidth: CGFloat = 320
    private let dragActiveHeight: CGFloat = 226
    private let minimumHeight: CGFloat = 108
    private let maximumHeight: CGFloat = 340
    private let floatingTopLeftDefaultsKey = "DropSqueeze.DropZoneFloatingTopLeft"

    init(model: AppModel) {
        self.model = model
        let initialSize = NSSize(width: panelWidth, height: 174)
        let panel = DropZoneNSPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = (model.settings.dropZoneDockPosition == .floating)
        panel.hidesOnDeactivate = false
        panel.onPasteCommand = { [weak model] in
            model?.pasteFromClipboardIntoDropZone()
        }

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
            onClose: { [weak self] in
                self?.hide()
            }
        )
        let hostingView = NSHostingView(rootView: dropZoneView)
        hostingView.sizingOptions = []
        hostingView.unregisterDraggedTypes()
        let containerView = DropReceivingContainerView(
            hostedView: hostingView,
            podState: podState,
            hapticsEnabled: { [weak model] in
                model?.settings.hapticFeedbackEnabled ?? true
            },
            onDragSessionChanged: { [weak self] inside in
                self?.handleDragSessionInsideWindowChanged(inside)
            },
            onFilesDropped: { [weak self] urls, slot, modifierMode in
                self?.handleDroppedFiles(urls, presetSlot: slot, modifierMode: modifierMode)
            }
        )
        panel.contentView = containerView

        positionPanel()
        wireModelAndSettings()
        installEventMonitors()
    }

    deinit {
        autoHideWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor) }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
        if let localMouseUpMonitor { NSEvent.removeMonitor(localMouseUpMonitor) }
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
    }

    func show() {
        autoHideWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        temporarilyShownForDrag = false
        temporarilyShownAtCursor = false
        dragInProgress = false
        isDragSessionInsideWindow = false
        podState.isExternalFileDragActive = false
        podState.isDropTargeted = false
        podState.targetedSlot = nil
        presentPanelAnimated()
        model.setDropZoneVisible(true)
    }

    func hide() {
        autoHideWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        temporarilyShownForDrag = false
        temporarilyShownAtCursor = false
        dragInProgress = false
        isDragSessionInsideWindow = false
        podState.isExternalFileDragActive = false
        podState.isDropTargeted = false
        podState.targetedSlot = nil
        podState.activeModifierMode = .standard
        model.setDropZoneVisible(false)
        dismissPanelAnimated()
    }

    func stop() {
        autoHideWorkItem?.cancel()
        deferredDragResetWorkItem?.cancel()
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor) }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
        if let localMouseUpMonitor { NSEvent.removeMonitor(localMouseUpMonitor) }
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        globalDragMonitor = nil
        globalMouseUpMonitor = nil
        localMouseUpMonitor = nil
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        moveObserver = nil
    }

    private func wireModelAndSettings() {
        model.showDropZoneHandler = { [weak self] in self?.show() }
        model.hideDropZoneHandler = { [weak self] in self?.hide() }
        model.dropZoneIsPresentedProvider = { [weak self] in self?.panel.isVisible ?? false }
        model.dropAcceptedHandler = { [weak self] in
            guard let self else { return }
            self.autoHideWorkItem?.cancel()
            self.deferredDragResetWorkItem?.cancel()
            self.activeFileDragChangeCount = nil
            self.dragInProgress = false
            self.isDragSessionInsideWindow = false
            self.podState.isExternalFileDragActive = false
            self.podState.isDropTargeted = false
            self.podState.targetedSlot = nil
            self.shakeDetector.reset()
        }

        model.settings.$dropZoneDockPosition
            .dropFirst()
            .sink { [weak self] position in
                guard let self else { return }
                self.panel.isMovableByWindowBackground = (position == .floating)
                self.temporarilyShownAtCursor = false
                if self.panel.isVisible {
                    self.repositionAnimated(for: position)
                } else {
                    self.positionPanel()
                }
            }
            .store(in: &cancellables)

        model.settings.$dropZonePinned
            .dropFirst()
            .sink { [weak self] pinned in
                guard let self else { return }
                if pinned {
                    self.autoHideWorkItem?.cancel()
                } else {
                    self.scheduleAutoHideIfTemporary(delay: 6.5)
                }
            }
            .store(in: &cancellables)

        podState.$isHovered
            .dropFirst()
            .sink { [weak self] hovering in
                guard let self else { return }
                if hovering {
                    self.autoHideWorkItem?.cancel()
                } else {
                    self.scheduleAutoHideIfTemporary(delay: 6.5)
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(model.$isManualQueueRunning, model.$dropShelfItems)
            .dropFirst()
            .sink { [weak self] isRunning, shelfItems in
                guard let self else { return }
                if !isRunning && !shelfItems.isEmpty && !self.podState.isHovered {
                    self.scheduleAutoHideIfTemporary(delay: 6.5)
                }
            }
            .store(in: &cancellables)

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.persistFloatingOriginIfNeeded()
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
           !panel.isVisible,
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
            presentPanelAnimated(on: screen, nearCursor: pointer)
            return
        }

        let inEdgeHotzone = isPointerInEdgeHotzone(pointer, screen: screen, dockPosition: model.settings.dropZoneDockPosition)
        let nearVisiblePanel = panel.isVisible && panel.frame.insetBy(dx: -36, dy: -36).contains(pointer)
        guard inEdgeHotzone || nearVisiblePanel else { return }

        if !panel.isVisible && !temporarilyShownForDrag {
            temporarilyShownForDrag = true
            temporarilyShownAtCursor = false
            dragInProgress = true
            dropCountWhenShown = model.dropRequestCount
            lastTargetPanelHeight = max(lastTargetPanelHeight, dragActiveHeight)
            podState.isExternalFileDragActive = true
            presentPanelAnimated(on: screen)
        } else {
            autoHideWorkItem?.cancel()
            dragInProgress = true
            podState.isExternalFileDragActive = true
        }
    }

    private func isPointerInEdgeHotzone(_ pointer: NSPoint, screen: NSScreen, dockPosition: DropZoneDockPosition) -> Bool {
        let visible = screen.visibleFrame
        switch dockPosition {
        case .topNotch:
            return pointer.y >= visible.maxY - 120 && abs(pointer.x - screen.frame.midX) <= 320
        case .leftEdge:
            return pointer.x <= visible.minX + 64
        case .rightEdge:
            return pointer.x >= visible.maxX - 64
        case .floating:
            return pointer.y >= visible.maxY - 120 && abs(pointer.x - screen.frame.midX) <= 320
        }
    }

    private func handleGlobalMouseUp() {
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
        isDragSessionInsideWindow = inside
        if inside {
            dragInProgress = true
        } else {
            dragInProgress = false
            podState.isExternalFileDragActive = false
            podState.activeModifierMode = .standard
            if temporarilyShownForDrag {
                scheduleAutoHideIfTemporary(delay: 1.0, onlyIfNoDropAccepted: true)
            }
        }
    }

    private func handleDroppedFiles(_ urls: [URL], presetSlot: DropPresetSlot?, modifierMode: DropModifierMode) {
        NSLog("[DropZone] handleDroppedFiles count=%d slot=%@", urls.count, presetSlot?.rawValue ?? "none")
        deferredDragResetWorkItem?.cancel()
        autoHideWorkItem?.cancel()
        isDragSessionInsideWindow = false
        dragInProgress = false
        podState.isDropTargeted = false
        podState.targetedSlot = nil
        podState.isExternalFileDragActive = false
        podState.activeModifierMode = .standard
        model.processDroppedURLs(urls, presetSlot: presetSlot, modifierMode: modifierMode)
    }

    private func handleDragOutCompleted(operation: NSDragOperation) {
        guard operation != [] else { return }
        if model.settings.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        scheduleAutoHideIfTemporary(delay: 0.55)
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
            if !onlyIfNoDropAccepted && self.podState.isHovered {
                return
            }
            self.temporarilyShownForDrag = false
            self.temporarilyShownAtCursor = false
            self.dragInProgress = false
            self.dismissPanelAnimated()
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func presentPanelAnimated(on requestedScreen: NSScreen? = nil, nearCursor: NSPoint? = nil) {
        presentationGeneration += 1
        let generation = presentationGeneration
        isAnimatingPresentation = true
        let desiredSize = temporarilyShownForDrag
            ? NSSize(width: panelWidth, height: max(panel.frame.height, dragActiveHeight))
            : panel.frame.size
        guard let target = targetFrame(size: desiredSize, on: requestedScreen, nearCursor: nearCursor) else {
            isAnimatingPresentation = false
            return
        }

        if temporarilyShownForDrag {
            // Avoid moving/resizing the panel with animations during an active CoreDrag session.
            isProgrammaticMove = true
            panel.setFrame(target, display: true)
            isProgrammaticMove = false
            panel.alphaValue = 0.0
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.presentationGeneration == generation else { return }
                    self.isAnimatingPresentation = false
                }
            }
            return
        }

        var startFrame = target
        switch model.settings.dropZoneDockPosition {
        case .leftEdge where nearCursor == nil:
            startFrame.origin.x -= 16
        case .rightEdge where nearCursor == nil:
            startFrame.origin.x += 16
        default:
            startFrame.origin.y += 10
        }

        isProgrammaticMove = true
        panel.setFrame(startFrame, display: false)
        panel.alphaValue = 0.0
        panel.orderFrontRegardless()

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
        guard panel.isVisible else {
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

    private func repositionAnimated(for position: DropZoneDockPosition) {
        guard let target = targetFrame(size: panel.frame.size) else { return }
        isProgrammaticMove = true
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
            // Anchor top edge so the panel expands downward
            nextFrame.origin.y = current.maxY - targetHeight
        case .leftEdge, .rightEdge:
            // Keep vertical center stable within screen bounds
            nextFrame.origin.y = current.origin.y - delta / 2
            if let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
                let visible = screen.visibleFrame
                nextFrame.origin.y = min(visible.maxY - targetHeight - 10, max(visible.minY + 10, nextFrame.origin.y))
            }
        }

        if !panel.isVisible || isAnimatingPresentation || isActiveDrag {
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

    private func targetFrame(size: NSSize, on requestedScreen: NSScreen? = nil, nearCursor: NSPoint? = nil) -> NSRect? {
        guard let screen = requestedScreen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        let visible = screen.visibleFrame

        if let cursor = nearCursor {
            let inset = visible.insetBy(dx: 12, dy: 12)
            let x = min(inset.maxX - size.width, max(inset.minX, cursor.x - size.width / 2))
            let y = min(inset.maxY - size.height, max(inset.minY, cursor.y - size.height * 0.45))
            podState.isNotchAttached = false
            return NSRect(origin: NSPoint(x: x, y: y), size: size)
        }

        switch model.settings.dropZoneDockPosition {
        case .topNotch:
            let hasNotch = screen.safeAreaInsets.top > 0
            podState.isNotchAttached = hasNotch
            let topMargin: CGFloat = hasNotch ? 2 : 8
            let origin = NSPoint(
                x: screen.frame.midX - size.width / 2,
                y: visible.maxY - size.height - topMargin
            )
            return NSRect(origin: origin, size: size)

        case .leftEdge:
            podState.isNotchAttached = false
            let y = min(visible.maxY - size.height - 16, max(visible.minY + 16, visible.midY + 40 - size.height / 2))
            return NSRect(origin: NSPoint(x: visible.minX + 10, y: y), size: size)

        case .rightEdge:
            podState.isNotchAttached = false
            let y = min(visible.maxY - size.height - 16, max(visible.minY + 16, visible.midY + 40 - size.height / 2))
            return NSRect(origin: NSPoint(x: visible.maxX - size.width - 10, y: y), size: size)

        case .floating:
            podState.isNotchAttached = false
            if let saved = loadFloatingTopLeft() {
                let x = min(visible.maxX - size.width - 8, max(visible.minX + 8, saved.x))
                let topY = min(visible.maxY - 8, max(visible.minY + size.height + 8, saved.y))
                return NSRect(origin: NSPoint(x: x, y: topY - size.height), size: size)
            }
            let origin = NSPoint(
                x: screen.frame.midX - size.width / 2,
                y: visible.maxY - size.height - 12
            )
            return NSRect(origin: origin, size: size)
        }
    }

    private func persistFloatingOriginIfNeeded() {
        guard !isProgrammaticMove,
              !temporarilyShownAtCursor,
              model.settings.dropZoneDockPosition == .floating,
              panel.isVisible else { return }
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        UserDefaults.standard.set(NSStringFromPoint(topLeft), forKey: floatingTopLeftDefaultsKey)
    }

    private func loadFloatingTopLeft() -> NSPoint? {
        guard let raw = UserDefaults.standard.string(forKey: floatingTopLeftDefaultsKey) else { return nil }
        return NSPointFromString(raw)
    }

    private func positionPanel(on requestedScreen: NSScreen? = nil) {
        guard let target = targetFrame(size: panel.frame.size, on: requestedScreen) else { return }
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

    let onPreferredHeightChanged: ((CGFloat) -> Void)?
    let onDragOutCompleted: ((NSDragOperation) -> Void)?
    let onClose: () -> Void

    @State private var isDropWellHovered = false
    @State private var copiedShelfNotice = false

    init(
        model: AppModel,
        podState: DropPodControllerState? = nil,
        onPreferredHeightChanged: ((CGFloat) -> Void)? = nil,
        onDragOutCompleted: ((NSDragOperation) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self._settings = ObservedObject(wrappedValue: model.settings)
        self._purchaseManager = ObservedObject(wrappedValue: model.purchaseManager)
        self._podState = ObservedObject(wrappedValue: podState ?? DropPodControllerState())
        self.onPreferredHeightChanged = onPreferredHeightChanged
        self.onDragOutCompleted = onDragOutCompleted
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
        if podState.isDropTargeted || podState.targetedSlot != nil || podState.isExternalFileDragActive {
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
        return .accentColor
    }

    var body: some View {
        VStack(spacing: 10) {
            headerBar

            switch activeMode {
            case .standby:
                standbyDropWell
                if let notice = model.dropZoneNotice, !notice.isEmpty {
                    standbyNoticeBanner(notice)
                }
                standbyFooterBar
            case .dragActive:
                dragActiveWell
                dragQuickSlotsSection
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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
                                    colors: [activeAccentColor.opacity(0.20), activeAccentColor.opacity(0.05)],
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
                            activeMode == .dragActive ? activeAccentColor : DesignTokens.panelTopBorder,
                            activeMode == .dragActive ? activeAccentColor.opacity(0.55) : DesignTokens.panelBottomBorder
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: activeMode == .dragActive ? 1.75 : 1
                )
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(key: DropPodHeightPreferenceKey.self, value: proxy.size.height)
            }
        }
        .onPreferenceChange(DropPodHeightPreferenceKey.self) { height in
            onPreferredHeightChanged?(height)
        }
        .onHover { hovering in
            podState.isHovered = hovering
        }
        .animation(DesignTokens.quickSpring, value: podState.isDropTargeted)
        .animation(DesignTokens.quickSpring, value: podState.targetedSlot)
        .animation(DesignTokens.quickSpring, value: podState.activeModifierMode)
        .animation(DesignTokens.smoothSpring, value: activeModeTitleKey)
        .animation(DesignTokens.smoothSpring, value: podState.isBatchExpanded)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("DropSqueeze 文件压缩区，拖入图片、GIF、PDF、MOV、MP4 或 M4V"))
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

            if model.canUndoClipboardCompression {
                Button(L10n.tr("撤销剪贴板")) {
                    model.undoClipboardCompression()
                }
                .buttonStyle(.softSurface(size: .mini))
            }

            dockMenuButton
            pinButton
            closeButton
        }
    }

    @ViewBuilder
    private var headerLeadingIcon: some View {
        switch activeMode {
        case .processing:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 20, height: 20)
        case .dragActive:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(activeAccentColor)
                .frame(width: 20, height: 20)
        case .resultSingle, .resultBatch:
            ZStack {
                Circle()
                    .fill(DesignTokens.emerald.opacity(0.18))
                    .frame(width: 20, height: 20)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(DesignTokens.emerald)
            }
        case .standby:
            AppBrandIcon(size: 20)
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
                Text(L10n.tr("正在静默压缩…"))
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
            if let item = model.dropShelfItems.first {
                Text(item.savedBytes > 0 ? L10n.tr("已省 %@", model.formattedSize(item.savedBytes)) : L10n.tr("处理完成"))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        case .resultBatch:
            let count = model.dropShelfItems.count
            let saved = model.dropShelfTotalSavedBytes
            Text(saved > 0 ? L10n.tr("%d 个文件 · 已省 %@", count, model.formattedSize(saved)) : L10n.tr("%d 个文件已就绪", count))
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private var dragHeaderTitle: String {
        if let targetedSlot = podState.targetedSlot {
            switch targetedSlot {
            case .chatCompact: return L10n.tr("松开按「聊天小图」压缩")
            case .webWebP: return L10n.tr("松开按「网页 WebP」压缩")
            case .mutedVideo: return L10n.tr("松开按「录屏静音」压缩")
            }
        }
        switch podState.activeModifierMode {
        case .aggressive: return L10n.tr("松开以极限压缩")
        case .highFidelity: return L10n.tr("松开以高保真压缩")
        case .standard: return L10n.tr("松开立即压缩")
        }
    }

    private var dockMenuButton: some View {
        Menu {
            ForEach(DropZoneDockPosition.allCases) { position in
                Button {
                    settings.setDropZoneDockPosition(position)
                } label: {
                    HStack {
                        Image(systemName: position.systemImage)
                        Text(L10n.tr(position.title))
                        if settings.dropZoneDockPosition == position {
                            Spacer()
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Divider()
            Button {
                settings.setDropZoneShakeToSummonEnabled(!settings.dropZoneShakeToSummonEnabled)
            } label: {
                HStack {
                    Text(L10n.tr("拖文件晃动鼠标呼出"))
                    if settings.dropZoneShakeToSummonEnabled {
                        Spacer()
                        Image(systemName: "checkmark")
                    }
                }
            }
            Divider()
            Text(L10n.tr("快捷键：⌥⇧D 显示/隐藏"))
        } label: {
            Image(systemName: settings.dropZoneDockPosition.systemImage)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 20, height: 20)
        .background(DesignTokens.controlFill.opacity(0.75), in: Circle())
        .overlay(Circle().strokeBorder(DesignTokens.cardBorder.opacity(0.6), lineWidth: 0.75))
        .help(L10n.tr("停靠位置与呼出选项"))
        .accessibilityLabel(L10n.tr("停靠位置与呼出选项"))
    }

    private var pinButton: some View {
        Button {
            withAnimation(DesignTokens.quickSpring) {
                settings.setDropZonePinned(!settings.dropZonePinned)
            }
        } label: {
            Image(systemName: settings.dropZonePinned ? "pin.fill" : "pin")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(settings.dropZonePinned ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.iconCircle(size: 20))
        .help(settings.dropZonePinned ? L10n.tr("已固定，点击取消固定") : L10n.tr("固定在屏幕上，拖出后不自动隐藏"))
        .accessibilityLabel(settings.dropZonePinned ? L10n.tr("已固定，点击取消固定") : L10n.tr("固定在屏幕上，拖出后不自动隐藏"))
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .bold))
        }
        .buttonStyle(.iconCircle(size: 20))
        .help(L10n.tr("隐藏压缩舱"))
        .accessibilityLabel(L10n.tr("隐藏压缩舱"))
    }

    // MARK: - State A: Standby Drop Well

    private var standbyDropWell: some View {
        ZStack(alignment: .topTrailing) {
            Button {
                model.chooseFilesForDropZone()
            } label: {
                VStack(spacing: 5) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(isDropWellHovered ? 0.18 : 0.11))
                            .frame(width: 30, height: 30)
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 13, weight: .semibold))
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
                .padding(.vertical, 14)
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
                withAnimation(DesignTokens.quickSpring) {
                    isDropWellHovered = hovering
                }
            }

            Button {
                model.pasteFromClipboardIntoDropZone()
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .buttonStyle(.iconCircle(size: 22))
            .padding(7)
            .help(L10n.tr("粘贴剪贴板中的图片或文件 (⌘V)"))
            .accessibilityLabel(L10n.tr("粘贴剪贴板中的图片或文件 (⌘V)"))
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

    private var standbyFooterBar: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(CompressionScenario.allCases) { scenario in
                    Button {
                        model.applyCompressionScenario(scenario)
                    } label: {
                        HStack {
                            Text("\(L10n.tr(scenario.title))\(scenario.requiredProFeature == nil ? "" : " · Pro") · \(L10n.tr(scenario.detail))")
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
                            model.applySavedProfile(profile)
                        } label: {
                            HStack {
                                Text(L10n.tr("应用：%@", profile.name))
                                if settings.activeSavedProfile?.id == profile.id {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(settings.activeScenarioDisplayTitle)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(DesignTokens.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
            )

            Spacer(minLength: 4)

            if !purchaseManager.isPro && model.weeklySavedBytes >= 5_000_000 {
                Button {
                    model.requestPro(for: .general)
                } label: {
                    StatusBadge(
                        title: L10n.tr("已省 %@", model.formattedSize(model.weeklySavedBytes)),
                        systemImage: "sparkles",
                        color: .accentColor,
                        isSubtle: true
                    )
                }
                .buttonStyle(.tactile)
            }

            audioToggleButton
        }
    }

    private var audioToggleButton: some View {
        Button {
            withAnimation(DesignTokens.quickSpring) {
                settings.setVideoIncludesAudio(!settings.videoIncludesAudio)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: settings.videoIncludesAudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 9))
                Text(settings.videoIncludesAudio ? L10n.tr("有声") : L10n.tr("静音"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                settings.videoIncludesAudio ? DesignTokens.controlFill : Color.accentColor.opacity(0.16),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        settings.videoIncludesAudio ? DesignTokens.cardBorder : Color.accentColor.opacity(0.35),
                        lineWidth: 0.75
                    )
            )
            .foregroundStyle(settings.videoIncludesAudio ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.tactile)
        .help(settings.videoIncludesAudio ? L10n.tr("点击切换为静音/剥离音频") : L10n.tr("已开启录屏静音，点击恢复保留音频"))
    }

    // MARK: - State B: Drag Active & Quick Channels

    private var dragActiveWell: some View {
        VStack(spacing: 6) {
            Text(dragWellPrimaryPrompt)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(activeAccentColor)
                .lineLimit(1)

            HStack(spacing: 6) {
                modifierChip(
                    key: "⌥",
                    label: L10n.tr("极限压缩"),
                    isActive: podState.activeModifierMode == .aggressive,
                    color: .orange
                )
                modifierChip(
                    key: "⇧",
                    label: L10n.tr("高保真"),
                    isActive: podState.activeModifierMode == .highFidelity,
                    color: DesignTokens.emerald
                )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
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

    private func modifierChip(key: String, label: String, isActive: Bool, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .foregroundStyle(isActive ? .white : .secondary)
        .background(isActive ? color : DesignTokens.controlFill, in: Capsule())
        .overlay(
            Capsule().strokeBorder(isActive ? color : DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }

    private var dragQuickSlotsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.tr("或投递到快捷通道"))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)

            HStack(spacing: 6) {
                presetDropSlot(.chatCompact, title: L10n.tr("聊天小图"), subtitle: "≤2 MB", icon: "message.fill")
                presetDropSlot(.webWebP, title: L10n.tr("网页 WebP"), subtitle: "WebP", icon: "globe")
                presetDropSlot(.mutedVideo, title: L10n.tr("录屏静音"), subtitle: L10n.tr("去音轨"), icon: "speaker.slash.fill")
            }
        }
    }

    private func presetDropSlot(_ slot: DropPresetSlot, title: String, subtitle: String, icon: String) -> some View {
        let isSlotTargeted = podState.targetedSlot == slot
        return VStack(spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(.system(size: 8.5))
                .foregroundStyle(isSlotTargeted ? Color.white.opacity(0.85) : .secondary)
                .lineLimit(1)
        }
        .foregroundStyle(isSlotTargeted ? Color.white : Color.primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
        .background(
            isSlotTargeted ? Color.accentColor : DesignTokens.controlFill.opacity(0.85),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isSlotTargeted ? Color.white.opacity(0.35) : DesignTokens.cardBorder,
                    lineWidth: isSlotTargeted ? 1 : 0.6
                )
        )
        .scaleEffect(isSlotTargeted ? 1.03 : 1.0)
        .animation(DesignTokens.quickSpring, value: isSlotTargeted)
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
                        .animation(DesignTokens.quickSpring, value: progress)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                if model.isManualQueueRunning {
                    Button {
                        model.isManualQueuePaused ? model.resumeManualQueue() : model.pauseManualQueue()
                    } label: {
                        Image(systemName: model.isManualQueuePaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.iconCircle(size: 20))
                    .help(model.isManualQueuePaused ? L10n.tr("继续") : L10n.tr("暂停"))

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

        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ShelfThumbnailView(
                    url: outputURL,
                    kind: item.kind,
                    size: 44,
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
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if percent > 0 {
                            Text("-\(percent)%")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(DesignTokens.emerald)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(DesignTokens.emerald.opacity(0.14), in: Capsule())
                        }
                    }
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 2) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("拖出"))
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(DesignTokens.cardElevatedFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                NativeFileDragOverlay(
                    urls: dragURLs,
                    onDragEnded: { operation in
                        onDragOutCompleted?(operation)
                    }
                )
            }
            .help(L10n.tr("按住直接拖放"))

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

                if item.resolvedSourceURL != nil && (item.kind == .imageFile || item.kind == .videoFile) {
                    Button(L10n.tr("对比")) {
                        model.requestComparison(for: item)
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("对比原件与结果"))
                }

                if model.canQuickAdjust(item) {
                    Button("50%") {
                        model.downscaleShelfItem(item)
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("将结果分辨率缩小 50%"))

                    Button(L10n.tr("再压")) {
                        model.recompressShelfItem(item)
                    }
                    .buttonStyle(.softSurface(size: .mini))
                    .help(L10n.tr("以更低画质再次压缩"))
                }

                if let recognizedText = model.latestRecognizedText, !recognizedText.isEmpty {
                    Button {
                        model.copyLatestRecognizedText()
                        flashCopiedNotice()
                    } label: {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .buttonStyle(.iconCircle(size: 21))
                    .help(L10n.tr("提取文字"))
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

                Button {
                    withAnimation(DesignTokens.quickSpring) {
                        model.clearDropShelf()
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.iconCircle(size: 21, destructive: true))
                .help(L10n.tr("清空结果"))
            }
        }
    }

    // MARK: - State D2: Batch Result Shelf

    private var batchResultShelf: some View {
        let count = model.dropShelfItems.count
        let percent = model.dropShelfSavingPercent
        let validURLs = model.dropShelfValidOutputURLs

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    StackedThumbnailsView(items: model.dropShelfItems, size: 40)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("%d 个已压缩文件", count))
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text("\(model.formattedSize(model.dropShelfTotalOriginalBytes)) → \(model.formattedSize(model.dropShelfTotalResultBytes))")
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if percent > 0 {
                                Text("-\(percent)%")
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(DesignTokens.emerald)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(DesignTokens.emerald.opacity(0.14), in: Capsule())
                            }
                        }

                        Text(L10n.tr("按住直接拖出全部"))
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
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
                    withAnimation(DesignTokens.quickSpring) {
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

            if podState.isBatchExpanded {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.dropShelfItems) { item in
                            batchItemRow(item)
                        }
                    }
                }
                .frame(maxHeight: 132)
            }

            HStack(spacing: 6) {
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

                Button(L10n.tr("定位全部")) {
                    model.revealOutputFiles(model.dropShelfItems)
                }
                .buttonStyle(.softSurface(size: .mini))

                Spacer(minLength: 4)

                Button(L10n.tr("清空")) {
                    withAnimation(DesignTokens.quickSpring) {
                        podState.isBatchExpanded = false
                        model.clearDropShelf()
                    }
                }
                .buttonStyle(.softSurface(size: .mini, destructive: true))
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
                    size: 26,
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
                model.revealOutputFiles([item])
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 8.5, weight: .semibold))
            }
            .buttonStyle(.iconCircle(size: 18))

            Button {
                withAnimation(DesignTokens.quickSpring) {
                    model.removeDropShelfItem(item)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.iconCircle(size: 18, destructive: true))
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
        withAnimation(DesignTokens.quickSpring) {
            copiedShelfNotice = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(DesignTokens.quickSpring) {
                copiedShelfNotice = false
            }
        }
    }
}
