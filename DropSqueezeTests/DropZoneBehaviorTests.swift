//
//  DropZoneBehaviorTests.swift
//  DropSqueezeTests
//
//  Created by lijianzhong on 2026/12/12.
//

import AppKit
import Carbon
import SwiftUI
import XCTest
@testable import DropSqueeze

final class DropZoneBehaviorTests: XCTestCase {

    func testShakeDetectorIgnoresStraightDrag() {
        var detector = FileDragShakeDetector()
        let start = 100.0
        for step in 0..<8 {
            let triggered = detector.record(x: CGFloat(step * 20), timestamp: start + Double(step) * 0.04)
            XCTAssertFalse(triggered)
        }
    }

    func testShakeDetectorTriggersOnThreeReversalsAndRespectsCooldown() {
        var detector = FileDragShakeDetector()
        let t = 200.0
        let xs: [CGFloat] = [100, 140, 105, 145, 108]
        var triggers = 0
        for (idx, x) in xs.enumerated() {
            if detector.record(x: x, timestamp: t + Double(idx) * 0.06) {
                triggers += 1
            }
        }
        XCTAssertEqual(triggers, 1)

        // Cooldown suppresses immediate re-trigger
        let xsImmediate: [CGFloat] = [100, 140, 105, 145, 108]
        for (idx, x) in xsImmediate.enumerated() {
            XCTAssertFalse(detector.record(x: x, timestamp: t + 0.40 + Double(idx) * 0.04))
        }
    }

    @MainActor
    func testRulesSettingsTracksActiveScenarioAndDropZonePreferences() throws {
        let suiteName = "DropSqueezeTests.dropzone.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = LocalizationManager.shared
        let previousLang = manager.currentLanguage
        manager.currentLanguage = .zhHans
        defer { manager.currentLanguage = previousLang }

        let settings = RulesSettings(defaults: defaults)
        XCTAssertEqual(settings.dropZoneDockPosition, .topNotch)
        XCTAssertTrue(settings.dropZoneShakeToSummonEnabled)
        XCTAssertFalse(settings.dropZonePinned)
        XCTAssertTrue(settings.dropZoneAlwaysOnEdge)
        XCTAssertFalse(settings.replaceOriginalByDefault)
        XCTAssertEqual(settings.toggleDropZoneShortcut, .defaultToggleDropZone)
        XCTAssertEqual(settings.compressClipboardShortcut, .defaultCompressClipboard)

        settings.setDropZoneDockPosition(.rightEdge)
        settings.setDropZoneShakeToSummonEnabled(false)
        settings.setDropZonePinned(true)
        settings.setDropZoneAlwaysOnEdge(false)
        settings.setDropZoneEdgeVerticalRatio(0.99)
        settings.setReplaceOriginalByDefault(true)
        let customShortcut = HotKeyShortcut(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey))
        settings.setToggleDropZoneShortcut(customShortcut)
        settings.setCompressClipboardShortcut(nil)
        settings.applyScenario(.weChat)

        let reloaded = RulesSettings(defaults: defaults)
        XCTAssertEqual(reloaded.dropZoneDockPosition, .rightEdge)
        XCTAssertFalse(reloaded.dropZoneShakeToSummonEnabled)
        XCTAssertTrue(reloaded.dropZonePinned)
        XCTAssertFalse(reloaded.dropZoneAlwaysOnEdge)
        XCTAssertEqual(reloaded.dropZoneEdgeVerticalRatio, 0.88, accuracy: 0.001)
        XCTAssertTrue(reloaded.replaceOriginalByDefault)
        XCTAssertEqual(reloaded.toggleDropZoneShortcut, customShortcut)
        XCTAssertNil(reloaded.compressClipboardShortcut)
        XCTAssertEqual(reloaded.activeScenario, .weChat)
        XCTAssertEqual(reloaded.activeScenarioDisplayTitle, "微信直发")

        reloaded.setImageQuality(0.55)
        XCTAssertNil(reloaded.activeScenario)
        XCTAssertEqual(reloaded.activeScenarioDisplayTitle, "自定义")
    }

    func testHotKeyShortcutDisplayFormatting() {
        XCTAssertEqual(HotKeyShortcut.defaultToggleDropZone.displayString, "⌥⇧D")
        XCTAssertEqual(HotKeyShortcut.defaultCompressClipboard.displayString, "⇧⌘C")
        let spaceOpt = HotKeyShortcut(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey | controlKey))
        XCTAssertEqual(spaceOpt.displayString, "⌃⌥Space")
    }

    func testMagneticEdgeSnapCalculationAndRatioClamping() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let size = NSSize(width: 316, height: 200)

        let leftSnap = DropZoneSnapLayout.snapTarget(
            for: NSRect(origin: NSPoint(x: 18, y: 500), size: size),
            in: visible
        )
        XCTAssertEqual(leftSnap.position, .leftEdge)

        let rightSnap = DropZoneSnapLayout.snapTarget(
            for: NSRect(origin: NSPoint(x: 1440 - 316 - 20, y: 300), size: size),
            in: visible
        )
        XCTAssertEqual(rightSnap.position, .rightEdge)

        let topSnap = DropZoneSnapLayout.snapTarget(
            for: NSRect(origin: NSPoint(x: 560, y: 875 - 200 - 15), size: size),
            in: visible
        )
        XCTAssertEqual(topSnap.position, .topNotch)

        let centerFloat = DropZoneSnapLayout.snapTarget(
            for: NSRect(origin: NSPoint(x: 560, y: 350), size: size),
            in: visible
        )
        XCTAssertEqual(centerFloat.position, .floating)

        let clampedLow = DropZoneSnapLayout.snapTarget(
            for: NSRect(origin: NSPoint(x: 10, y: 0), size: size),
            in: visible
        )
        XCTAssertEqual(clampedLow.verticalRatio, DropZoneSnapLayout.minVerticalRatio, accuracy: 0.001)
    }

    @MainActor
    func testReplaceOriginalAndUndoRestoresExactBytes() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DropZoneReplaceTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceURL = tempDir.appendingPathComponent("photo.png")
        let outputURL = tempDir.appendingPathComponent("photo-compressed.png")
        let originalBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4, 5, 6])
        let compressedBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 9])
        try originalBytes.write(to: sourceURL)
        try compressedBytes.write(to: outputURL)

        let model = AppModel()
        let item = HistoryItem(
            name: "photo.png",
            kind: .imageFile,
            originalBytes: Int64(originalBytes.count),
            resultBytes: Int64(compressedBytes.count),
            sourceURL: sourceURL,
            outputURL: outputURL
        )
        model.setDropShelfItemsForTesting([item])

        let replaced = await model.replaceOriginal(for: [item], allowAuthorizationPrompt: false)
        XCTAssertTrue(replaced)
        XCTAssertTrue(model.replacedShelfItemIDs.contains(item.id))
        XCTAssertTrue(model.canUndoReplace(item))
        XCTAssertEqual(try Data(contentsOf: sourceURL), compressedBytes)

        await model.undoReplaceOriginal(for: [item], silent: true)
        XCTAssertFalse(model.replacedShelfItemIDs.contains(item.id))
        XCTAssertFalse(model.canUndoReplace(item))
        XCTAssertEqual(try Data(contentsOf: sourceURL), originalBytes)
        model.clearDropShelf()
    }

    @MainActor
    func testRecompressShelfFromOriginalSourceDoesNotDoubleCompress() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DropZoneRecompressTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create a valid 200x200 noisy PNG so ImageCompressor produces compressible outputs.
        let size = NSSize(width: 200, height: 200)
        let image = NSImage(size: size)
        image.lockFocus()
        for idx in 0..<40 {
            NSColor(hue: CGFloat(idx) / 40.0, saturation: 0.85, brightness: 0.9, alpha: 1.0).setFill()
            NSRect(x: CGFloat(idx * 5), y: 0, width: 5, height: 200).fill()
        }
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let sourceURL = tempDir.appendingPathComponent("gradient.png")
        try pngData.write(to: sourceURL)

        let model = AppModel()
        model.settings.applyScenario(.balanced)
        model.processDroppedURLs([sourceURL])

        // Wait for queue completion
        let deadline = Date().addingTimeInterval(8.0)
        while (model.isManualQueueRunning || model.dropShelfItems.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let firstItem = try XCTUnwrap(model.dropShelfItems.first)
        let firstOutputURL = try XCTUnwrap(firstItem.resolvedOutputURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstOutputURL.path))

        // Switch mode in-place on the shelf; should re-encode from sourceURL and clean up old sidecar if different.
        model.applyScenarioAndRecompressIfNeeded(.highQuality)
        let recompressDeadline = Date().addingTimeInterval(8.0)
        while model.isRecompressingShelf && Date() < recompressDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(model.dropShelfItems.count, 1)
        XCTAssertEqual(model.dropShelfItems.first?.id, firstItem.id)
        model.clearDropShelf()
    }

    @MainActor
    func testAppModelDropZonePresentedProviderPreventsFloatingPillOverlap() {
        let model = AppModel()
        model.setDropZoneVisible(false)
        XCTAssertFalse(model.isDropZoneCurrentlyPresented)

        model.dropZoneIsPresentedProvider = { true }
        XCTAssertTrue(model.isDropZoneCurrentlyPresented)

        model.dropZoneIsPresentedProvider = { false }
        XCTAssertFalse(model.isDropZoneCurrentlyPresented)
    }

    func testExtractFileURLsReadsSingleAndMultipleFileURLsFromPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let fileA = URL(fileURLWithPath: "/tmp/a.png")
        let fileB = URL(fileURLWithPath: "/tmp/b.mp4")

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([fileA as NSURL]))
        XCTAssertEqual(DropReceivingContainerView.extractFileURLs(from: pasteboard), [fileA])

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([fileA as NSURL, fileB as NSURL]))
        XCTAssertEqual(DropReceivingContainerView.extractFileURLs(from: pasteboard), [fileA, fileB])
    }

    func testExtractFileURLsNormalizesFileReferenceURLs() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DropZoneRefTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempFile = tempDir.appendingPathComponent("sample.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: tempFile)

        let cfRef = CFURLCreateFileReferenceURL(kCFAllocatorDefault, tempFile as CFURL, nil)?.takeRetainedValue()
        let fileRefNSURL = try XCTUnwrap(cfRef as NSURL?)
        XCTAssertTrue(fileRefNSURL.isFileReferenceURL())

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([fileRefNSURL]))

        let extracted = DropReceivingContainerView.extractFileURLs(from: pasteboard)
        XCTAssertEqual(extracted.count, 1)
        let first = try XCTUnwrap(extracted.first)
        XCTAssertFalse((first as NSURL).isFileReferenceURL())
        XCTAssertEqual(first.pathExtension.lowercased(), "png")

        let expanded = BatchMediaFileScanner.expand([fileRefNSURL as URL])
        XCTAssertEqual(expanded.count, 1)
        XCTAssertEqual(expanded.first?.url.lastPathComponent, "sample.png")
    }

    @MainActor
    func testDropZoneViewRendersAllStatesWithoutCrashing() {
        let model = AppModel()
        let podState = DropPodControllerState()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 316, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: DropZoneView(model: model, podState: podState, onClose: {}))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(x: 0, y: 0, width: 316, height: 280)
        window.contentView = hostingView

        func renderPass(width: CGFloat = 316, height: CGFloat) {
            hostingView.frame = NSRect(x: 0, y: 0, width: width, height: height)
            hostingView.layoutSubtreeIfNeeded()
            if let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) {
                hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
            }
        }

        // 0. Peeking states
        podState.displayState = .peeking
        model.settings.setDropZoneDockPosition(.leftEdge)
        renderPass(width: 24, height: 76)
        model.settings.setDropZoneDockPosition(.topNotch)
        renderPass(width: 120, height: 28)

        // 1. Standby
        podState.displayState = .expanded
        podState.isContentVisible = true
        renderPass(height: 178)

        // 2. DragActive
        podState.isDropTargeted = true
        renderPass(height: 190)
        podState.isDropTargeted = false

        // 3. ResultSingle
        let item1 = HistoryItem(
            name: "photo.png",
            kind: .imageFile,
            originalBytes: 2_400_000,
            resultBytes: 420_000,
            sourceURL: URL(fileURLWithPath: "/tmp/photo.png"),
            outputURL: URL(fileURLWithPath: "/tmp/photo-compressed.png")
        )
        model.setDropShelfItemsForTesting([item1])
        renderPass(height: 210)

        // 4. ResultBatch (collapsed + expanded)
        let item2 = HistoryItem(
            name: "clip.mp4",
            kind: .videoFile,
            originalBytes: 12_000_000,
            resultBytes: 3_100_000,
            sourceURL: URL(fileURLWithPath: "/tmp/clip.mov"),
            outputURL: URL(fileURLWithPath: "/tmp/clip.mp4")
        )
        model.setDropShelfItemsForTesting([item1, item2])
        renderPass(height: 216)

        podState.isBatchExpanded = true
        renderPass(height: 320)
    }
}
