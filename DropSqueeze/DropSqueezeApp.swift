import AppKit
import SwiftUI
import UniformTypeIdentifiers

private final class CLIExitCodeBox: @unchecked Sendable {
    var value: Int32 = 0
}

@main
enum DropSqueezeEntryPoint {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let first = args.first, ["compress", "--help", "-h", "--version", "-v"].contains(first) {
            let semaphore = DispatchSemaphore(value: 0)
            let box = CLIExitCodeBox()
            Task.detached {
                box.value = await DropSqueezeCLI.run(arguments: args)
                semaphore.signal()
            }
            semaphore.wait()
            exit(box.value)
        }
        DropSqueezeApp.main()
    }
}

struct DropSqueezeApp: App {
    @NSApplicationDelegateAdaptor(AppCoordinator.self) private var coordinator

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: coordinator.model)
        } label: {
            MenuBarStatusLabel(model: coordinator.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarStatusLabel: View {
    @ObservedObject var model: AppModel

    private var isBusy: Bool {
        model.isProcessing || model.isManualQueueRunning
    }

    private var assetName: String {
        isBusy ? "MenuBarIconActive" : "MenuBarIcon"
    }

    var body: some View {
        Group {
            if NSImage(named: assetName) != nil {
                Image(assetName)
                    .renderingMode(.template)
            } else {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
            }
        }
        .accessibilityLabel("DropSqueeze")
    }
}

@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var dropZonePanel: DropZonePanelController?
    private var paywallWindow: PaywallWindowController?
    private var videoQuickEditWindow: VideoQuickEditWindowController?
    private var comparisonWindow: OutputComparisonWindowController?
    private var savingsCardWindow: SavingsCardWindowController?
    private var privacyPolicyWindow: PrivacyPolicyWindowController?
    private var compressionNotificationController: CompressionNotificationController?
    private var floatingPillPanel: FloatingPillPanelController?
    private var hotKeyManager: GlobalHotKeyManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let notifications = CompressionNotificationController()
        notifications.onUndoClipboardCompression = { [weak self] id in
            self?.model.undoClipboardCompression(notificationID: id)
        }
        model.compressionNotificationHandler = { [weak notifications] notice in
            notifications?.post(notice)
        }
        compressionNotificationController = notifications
        dropZonePanel = DropZonePanelController(model: model)
        floatingPillPanel = FloatingPillPanelController(model: model)
        paywallWindow = PaywallWindowController(model: model)
        model.showPaywallHandler = { [weak self] in
            self?.dismissMenuBarPopoverIfNeeded()
            self?.paywallWindow?.show()
        }
        videoQuickEditWindow = VideoQuickEditWindowController(model: model)
        model.showVideoQuickEditHandler = { [weak self] in
            self?.dismissMenuBarPopoverIfNeeded()
            self?.videoQuickEditWindow?.show()
        }
        comparisonWindow = OutputComparisonWindowController()
        model.showComparisonHandler = { [weak self] item in
            self?.dismissMenuBarPopoverIfNeeded()
            self?.comparisonWindow?.show(item: item)
        }
        savingsCardWindow = SavingsCardWindowController(model: model)
        model.showSavingsCardHandler = { [weak self] in
            self?.dismissMenuBarPopoverIfNeeded()
            self?.savingsCardWindow?.show()
        }
        privacyPolicyWindow = PrivacyPolicyWindowController()
        model.showPrivacyPolicyHandler = { [weak self] in
            self?.dismissMenuBarPopoverIfNeeded()
            self?.privacyPolicyWindow?.show()
        }
        let hotKeyManager = GlobalHotKeyManager(
            onStandardClipboardCompress: { [weak self] in self?.model.compressClipboardNow(aggressive: false) },
            onToggleDropZone: { [weak self] in self?.model.toggleDropZone() }
        )
        self.hotKeyManager = hotKeyManager
        let syncHotkeys: () -> Void = { [weak self] in
            guard let self, let manager = self.hotKeyManager else { return }
            let result = manager.apply(
                enabled: self.model.settings.globalHotkeysEnabled,
                toggleDropZone: self.model.settings.toggleDropZoneShortcut,
                compressClipboard: self.model.settings.compressClipboardShortcut
            )
            self.model.toggleDropZoneHotkeyConflict = !result.toggleDropZoneRegistered
            self.model.compressClipboardHotkeyConflict = !result.compressClipboardRegistered
        }
        syncHotkeys()
        model.globalHotkeysChangedHandler = { _ in
            syncHotkeys()
        }
        model.hotkeysConfigChangedHandler = {
            syncHotkeys()
        }
        model.hotkeysSuspendedChangedHandler = { [weak self] suspended in
            self?.hotKeyManager?.setSuspended(suspended)
        }
        model.start()
        if model.isDropZoneVisible {
            dropZonePanel?.restoreOnLaunch()
        } else if model.settings.dropZoneAlwaysOnEdge,
                  model.settings.dropZoneDockPosition != .floating {
            dropZonePanel?.showAsPeekingIfEdgeDocked()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager?.stop()
        dropZonePanel?.stop()
        model.stop()
    }

    private func dismissMenuBarPopoverIfNeeded() {
        if let keyWindow = NSApp.keyWindow,
           !keyWindow.styleMask.contains(.titled),
           !String(describing: type(of: keyWindow)).contains("StatusBar") {
            keyWindow.orderOut(nil)
        }
    }
}

enum DropSqueezeCLI {
    static func run(arguments: [String]) async -> Int32 {
        let command = arguments.first ?? "--help"
        if command == "--version" || command == "-v" {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            print("DropSqueeze \(version)")
            return 0
        }
        if command == "--help" || command == "-h" || command != "compress" {
            print("""
            DropSqueeze CLI
            Usage:
              DropSqueeze compress [--max-mb <MB>] [--webp] [--lossless-png] [--mute] [--keep-metadata] <file1> [file2 ...]
              DropSqueeze --version | --help
            """)
            return command == "compress" ? 1 : 0
        }

        var maxMB: Double?
        var useWebP = false
        var losslessPNG = false
        var muteVideo = false
        var stripMetadata = true
        var files: [String] = []
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--max-mb":
                guard index + 1 < arguments.count,
                      let value = Double(arguments[index + 1]),
                      value.isFinite,
                      (0.1...5_000.0).contains(value) else {
                    fputs("Error: --max-mb requires a number between 0.1 and 5000.\n", stderr)
                    return 1
                }
                maxMB = value
                index += 1
            case "--webp":
                useWebP = true
            case "--lossless-png":
                losslessPNG = true
            case "--mute":
                muteVideo = true
            case "--keep-metadata":
                stripMetadata = false
            default:
                if !arg.hasPrefix("-") {
                    files.append(arg)
                }
            }
            index += 1
        }

        guard !files.isEmpty else {
            fputs("Error: no input files provided.\n", stderr)
            return 1
        }

        var hadError = false
        for path in files {
            let inputURL = URL(fileURLWithPath: path)
            let ext = inputURL.pathExtension.lowercased()
            do {
                if ["mov", "mp4", "m4v"].contains(ext) {
                    let videoMaxMB: Int?
                    if let maxMB {
                        let rounded = Int(maxMB.rounded(.up))
                        guard (1...5_000).contains(rounded) else {
                            fputs("Error: video --max-mb must be between 1 and 5000 MB.\n", stderr)
                            return 1
                        }
                        videoMaxMB = rounded
                    } else {
                        videoMaxMB = nil
                    }
                    let outputURL = try await VideoTranscoder.transcodeToSmallerMP4(
                        inputURL,
                        preset: .standard720p,
                        codec: .automatic,
                        bitrateTarget: .automatic,
                        maximumFrameRate: .original,
                        includesAudio: !muteVideo,
                        maximumSizeMB: videoMaxMB
                    )
                    print("OK \(inputURL.lastPathComponent) -> \(outputURL.path)")
                } else {
                    let options = ImageCompressionOptions(
                        resizeRetinaTo1x: false,
                        outputWebP: useWebP,
                        outputTypeIdentifier: nil,
                        maxPixelDimension: nil,
                        jpegQuality: 0.86,
                        stripMetadata: stripMetadata,
                        maximumOutputSizeMB: maxMB,
                        pngOptimizationMode: losslessPNG ? .lossless : .smartLossy
                    )
                    if let result = try ImageCompressor.compressFile(at: inputURL, options: options) {
                        let outURL = try ImageCompressor.writeCompressedFile(result, beside: inputURL)
                        print("OK \(inputURL.lastPathComponent) (\(result.originalByteCount) -> \(result.data.count) bytes) -> \(outURL.path)")
                    } else {
                        print("SKIP \(inputURL.lastPathComponent) (already optimal)")
                    }
                }
            } catch {
                fputs("ERR \(inputURL.lastPathComponent): \(error.localizedDescription)\n", stderr)
                hadError = true
            }
        }
        return hadError ? 1 : 0
    }
}
