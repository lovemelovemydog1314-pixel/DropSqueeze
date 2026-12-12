//
//  DropZoneBehaviorTests.swift
//  DropSqueezeTests
//
//  Created by lijianzhong on 2026/12/12.
//

import AppKit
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

        settings.setDropZoneDockPosition(.rightEdge)
        settings.setDropZoneShakeToSummonEnabled(false)
        settings.setDropZonePinned(true)
        settings.applyScenario(.weChat)

        let reloaded = RulesSettings(defaults: defaults)
        XCTAssertEqual(reloaded.dropZoneDockPosition, .rightEdge)
        XCTAssertFalse(reloaded.dropZoneShakeToSummonEnabled)
        XCTAssertTrue(reloaded.dropZonePinned)
        XCTAssertEqual(reloaded.activeScenario, .weChat)
        XCTAssertEqual(reloaded.activeScenarioDisplayTitle, "微信直发")

        reloaded.setImageQuality(0.55)
        XCTAssertNil(reloaded.activeScenario)
        XCTAssertEqual(reloaded.activeScenarioDisplayTitle, "自定义")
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

    func testQuickSlotHitTestingMapsThreeChannelsAndMainWell() {
        let bounds = NSRect(x: 0, y: 0, width: 320, height: 226)
        XCTAssertNil(DropReceivingContainerView.quickSlot(at: NSPoint(x: 160, y: 30), in: bounds, slotsVisible: false))
        XCTAssertNil(DropReceivingContainerView.quickSlot(at: NSPoint(x: 160, y: 120), in: bounds, slotsVisible: true))
        XCTAssertEqual(DropReceivingContainerView.quickSlot(at: NSPoint(x: 50, y: 30), in: bounds, slotsVisible: true), .chatCompact)
        XCTAssertEqual(DropReceivingContainerView.quickSlot(at: NSPoint(x: 160, y: 30), in: bounds, slotsVisible: true), .webWebP)
        XCTAssertEqual(DropReceivingContainerView.quickSlot(at: NSPoint(x: 270, y: 30), in: bounds, slotsVisible: true), .mutedVideo)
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
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: DropZoneView(model: model, podState: podState, onClose: {}))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: 280)
        window.contentView = hostingView

        func renderPass(height: CGFloat) {
            hostingView.frame = NSRect(x: 0, y: 0, width: 320, height: height)
            hostingView.layoutSubtreeIfNeeded()
            if let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) {
                hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
            }
        }

        // 1. Standby
        renderPass(height: 174)

        // 2. DragActive
        podState.isDropTargeted = true
        podState.targetedSlot = .webWebP
        renderPass(height: 226)
        podState.isDropTargeted = false
        podState.targetedSlot = nil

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
        renderPass(height: 164)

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
        renderPass(height: 170)

        podState.isBatchExpanded = true
        renderPass(height: 300)
    }
}
