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

    @MainActor
    func testSavedProfileMatchingBuiltInScenarioKeepsItsOwnIdentity() throws {
        let suiteName = "DropSqueezeTests.saved-scenario.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = RulesSettings(defaults: defaults)
        settings.applyScenario(.balanced)
        XCTAssertEqual(settings.activeScenario, .balanced)

        let profile = try XCTUnwrap(settings.saveCurrentProfile(name: "我的均衡方案"))
        XCTAssertEqual(settings.activeSavedProfile?.id, profile.id)
        XCTAssertNil(settings.activeScenario, "A saved profile must not be reported as the built-in scenario with the same values.")
        XCTAssertEqual(settings.activeScenarioDisplayTitle, "我的均衡方案")

        // The identity survives relaunching from persisted defaults.
        let reloaded = RulesSettings(defaults: defaults)
        XCTAssertEqual(reloaded.activeSavedProfile?.id, profile.id)
        XCTAssertNil(reloaded.activeScenario)
        XCTAssertEqual(reloaded.activeScenarioDisplayTitle, "我的均衡方案")

        // Switching to the built-in scenario that has identical values still selects that scenario.
        reloaded.applyScenario(.balanced)
        XCTAssertEqual(reloaded.activeScenario, .balanced)
        XCTAssertNil(reloaded.activeSavedProfile)
        XCTAssertEqual(reloaded.activeScenarioDisplayTitle, L10n.tr("均衡"))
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
    func testManualQueueClearsCompletedJobsOnFinish() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DropZoneQueueAutoHideTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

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

        let deadline = Date().addingTimeInterval(8.0)
        while (model.isManualQueueRunning || model.dropShelfItems.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertFalse(model.isManualQueueRunning)
        XCTAssertTrue(model.queueJobs.isEmpty)
        XCTAssertFalse(model.history.isEmpty)

        model.clearDropShelf()
        model.clearHistory()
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

    func testCacheManagerPrunesByTTLAndLRUSizeCapRespectingProtectedURLs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CacheManagerTest-\(UUID().uuidString)", isDirectory: true)
        let cachesRoot = root.appendingPathComponent("Caches", isDirectory: true)
        let tempRoot = root.appendingPathComponent("Temp", isDirectory: true)
        try FileManager.default.createDirectory(at: cachesRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = CacheManager(cachesRoot: cachesRoot, temporaryRoot: tempRoot)
        let shelfDir = try XCTUnwrap(manager.ensureShelfStagingDirectory())
        let undoDir = try XCTUnwrap(manager.ensureUndoBackupDirectory())

        let now = Date()
        let expiredFile = shelfDir.appendingPathComponent("expired.png")
        let olderLRUFile = shelfDir.appendingPathComponent("older.png")
        let newerFile = shelfDir.appendingPathComponent("newer.png")
        let protectedFile = shelfDir.appendingPathComponent("protected.png")

        try Data(repeating: 0xAA, count: 100).write(to: expiredFile)
        try Data(repeating: 0xBB, count: 80).write(to: olderLRUFile)
        try Data(repeating: 0xCC, count: 60).write(to: newerFile)
        try Data(repeating: 0xDD, count: 50).write(to: protectedFile)

        // Make expiredFile and protectedFile older than 24h; olderLRUFile 2h old; newerFile 10m old.
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-90_000)], ofItemAtPath: expiredFile.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-90_000)], ofItemAtPath: protectedFile.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7_200)], ofItemAtPath: olderLRUFile.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-600)], ofItemAtPath: newerFile.path)

        let orphanUndo = undoDir.appendingPathComponent("orphan-item", isDirectory: true)
        try fm.createDirectory(at: orphanUndo, withIntermediateDirectories: true)
        try Data(repeating: 0xEE, count: 40).write(to: orphanUndo.appendingPathComponent("backup.png"))

        let staleTemp = tempRoot.appendingPathComponent(".dropsqueeze-stale.tmp")
        let freshTemp = tempRoot.appendingPathComponent("dropsqueeze-fresh.tmp")
        try Data(repeating: 0x11, count: 30).write(to: staleTemp)
        try Data(repeating: 0x22, count: 20).write(to: freshTemp)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7_200)], ofItemAtPath: staleTemp.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-60)], ofItemAtPath: freshTemp.path)

        // Cap at 140 bytes: protected (50) + newer (60) + freshTemp (20) = 130 <= 140; olderLRUFile (80) must be evicted.
        let freed = manager.prune(
            policy: .oneDay,
            maxBytes: 140,
            protectedURLs: [protectedFile],
            clearUndoBackups: true,
            now: now
        )

        XCTAssertGreaterThanOrEqual(freed, 100 + 80 + 40 + 30)
        XCTAssertFalse(fm.fileExists(atPath: expiredFile.path))
        XCTAssertFalse(fm.fileExists(atPath: olderLRUFile.path))
        XCTAssertTrue(fm.fileExists(atPath: newerFile.path))
        XCTAssertTrue(fm.fileExists(atPath: protectedFile.path))
        XCTAssertFalse(fm.fileExists(atPath: undoDir.path))
        XCTAssertFalse(fm.fileExists(atPath: staleTemp.path))
        XCTAssertTrue(fm.fileExists(atPath: freshTemp.path))
        XCTAssertEqual(manager.totalCacheBytes(), 130)
    }

    func testRemoveEmptyCompressedDirectoriesCleansEmptyTreeAndPreservesNonEmpty() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CompressedCleanupTest-\(UUID().uuidString)", isDirectory: true)
        let compressedRoot = root.appendingPathComponent("Compressed", isDirectory: true)
        let nestedEmpty = compressedRoot.appendingPathComponent("sub/deep", isDirectory: true)
        try fm.createDirectory(at: nestedEmpty, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("ds".utf8).write(to: nestedEmpty.appendingPathComponent(".DS_Store"))
        let removedFile = nestedEmpty.appendingPathComponent("photo.png")
        CacheManager.removeEmptyCompressedDirectories(containing: removedFile, stopAt: root)

        XCTAssertFalse(fm.fileExists(atPath: compressedRoot.path))
        XCTAssertTrue(fm.fileExists(atPath: root.path))

        // Non-empty Compressed folder should remain intact when another file is still inside.
        let branchA = compressedRoot.appendingPathComponent("a", isDirectory: true)
        let branchB = compressedRoot.appendingPathComponent("b", isDirectory: true)
        try fm.createDirectory(at: branchA, withIntermediateDirectories: true)
        try fm.createDirectory(at: branchB, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: branchB.appendingPathComponent("keep.png"))

        CacheManager.removeEmptyCompressedDirectories(containing: branchA.appendingPathComponent("gone.png"), stopAt: root)
        XCTAssertFalse(fm.fileExists(atPath: branchA.path))
        XCTAssertTrue(fm.fileExists(atPath: compressedRoot.path))
        XCTAssertTrue(fm.fileExists(atPath: branchB.appendingPathComponent("keep.png").path))
    }

    @MainActor
    func testReplaceOriginalByDefaultDoesNotCreateCompressedFolder() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DropNoCompressed-\(UUID().uuidString)", isDirectory: true)
        let sub = root.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let size = NSSize(width: 160, height: 160)
        let image = NSImage(size: size)
        image.lockFocus()
        for idx in 0..<32 {
            NSColor(hue: CGFloat(idx) / 32.0, saturation: 0.8, brightness: 0.9, alpha: 1.0).setFill()
            NSRect(x: CGFloat(idx * 5), y: 0, width: 5, height: 160).fill()
        }
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let sourceURL = sub.appendingPathComponent("shot.png")
        try pngData.write(to: sourceURL)

        let model = AppModel()
        let prevReplace = model.settings.replaceOriginalByDefault
        let prevPreserve = model.settings.preserveFolderStructure
        defer {
            model.settings.setReplaceOriginalByDefault(prevReplace)
            model.settings.setPreserveFolderStructure(prevPreserve)
            model.clearDropShelf()
        }

        model.settings.applyScenario(.balanced)
        model.settings.setReplaceOriginalByDefault(true)
        model.settings.setPreserveFolderStructure(true)
        model.processDroppedURLs([root])

        let deadline = Date().addingTimeInterval(8.0)
        while (model.isManualQueueRunning || model.dropShelfItems.isEmpty) && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertEqual(model.dropShelfItems.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Compressed").path))
    }

    @MainActor
    func testModeSwitchAfterReplaceOriginalAlwaysRecompressesFromPristineBackup() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("DropReplaceRecompress-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let width = 240
        let height = 240
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        ))
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let r = Int((sin(Double(x) * 0.055) * 0.5 + 0.5) * 200.0) + ((x ^ y) & 0x1F)
                let g = Int((cos(Double(y) * 0.048) * 0.5 + 0.5) * 200.0) + ((x * 3 + y) & 0x1F)
                let b = Int((sin(Double(x + y) * 0.032) * 0.5 + 0.5) * 200.0) + ((x + y * 5) & 0x1F)
                pixels[offset] = UInt8(min(255, max(0, r)))
                pixels[offset + 1] = UInt8(min(255, max(0, g)))
                pixels[offset + 2] = UInt8(min(255, max(0, b)))
                pixels[offset + 3] = 255
            }
        }
        let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let sourceURL = tempDir.appendingPathComponent("sample.png")
        try pngData.write(to: sourceURL)

        let model = AppModel()
        let prevReplace = model.settings.replaceOriginalByDefault
        defer {
            model.settings.setReplaceOriginalByDefault(prevReplace)
            model.clearDropShelf()
        }

        model.settings.setReplaceOriginalByDefault(true)
        model.settings.applyScenario(.messaging)
        model.processDroppedURLs([sourceURL])

        let firstDeadline = Date().addingTimeInterval(8.0)
        while (model.isManualQueueRunning || model.dropShelfItems.isEmpty) && Date() < firstDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let firstItem = try XCTUnwrap(model.dropShelfItems.first)
        XCTAssertTrue(model.canUndoReplace(firstItem))
        XCTAssertEqual(firstItem.originalBytes, Int64(pngData.count))
        XCTAssertLessThan(firstItem.resultBytes, Int64(pngData.count))

        model.applyScenarioAndRecompressIfNeeded(.highQuality)
        let recompressDeadline = Date().addingTimeInterval(8.0)
        while model.isRecompressingShelf && Date() < recompressDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let updatedItem = try XCTUnwrap(model.dropShelfItems.first)
        XCTAssertEqual(updatedItem.id, firstItem.id)
        XCTAssertEqual(updatedItem.originalBytes, Int64(pngData.count))
        XCTAssertTrue(model.canUndoReplace(updatedItem))

        await model.undoReplaceOriginal(for: [updatedItem], silent: true)
        XCTAssertEqual(try Data(contentsOf: sourceURL), pngData)
    }

    func testPeekingAndExpandedLayoutsShareExactAnchorEdges() {
        let screenFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1512, height: 944)
        let expandedSize = NSSize(width: 324, height: 384)

        for hasNotch in [false, true] {
            let expandedTop = DropZoneSnapLayout.expandedFrame(
                size: expandedSize,
                position: .topNotch,
                verticalRatio: 0.55,
                savedFloatingTopLeft: nil,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                hasNotch: hasNotch
            )
            let peekingTop = DropZoneSnapLayout.peekingFrame(
                position: .topNotch,
                verticalRatio: 0.55,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                hasNotch: hasNotch
            )
            XCTAssertEqual(expandedTop.midX, peekingTop.midX, accuracy: 0.001)
            XCTAssertEqual(expandedTop.maxY, peekingTop.maxY, accuracy: 0.001)

            let expandedLeft = DropZoneSnapLayout.expandedFrame(
                size: expandedSize,
                position: .leftEdge,
                verticalRatio: 0.55,
                savedFloatingTopLeft: nil,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                hasNotch: hasNotch
            )
            let peekingLeft = DropZoneSnapLayout.peekingFrame(
                position: .leftEdge,
                verticalRatio: 0.55,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                hasNotch: hasNotch
            )
            XCTAssertEqual(expandedLeft.minX, peekingLeft.minX, accuracy: 0.001)

            let expandedRight = DropZoneSnapLayout.expandedFrame(
                size: expandedSize,
                position: .rightEdge,
                verticalRatio: 0.55,
                savedFloatingTopLeft: nil,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                hasNotch: hasNotch
            )
            let peekingRight = DropZoneSnapLayout.peekingFrame(
                position: .rightEdge,
                verticalRatio: 0.55,
                visibleFrame: visibleFrame,
                screenFrame: screenFrame,
                hasNotch: hasNotch
            )
            XCTAssertEqual(expandedRight.maxX, peekingRight.maxX, accuracy: 0.001)
        }
    }

    @MainActor
    func testModeSwitchRequiresConfirmationWhenShelfHasItemsAndAppliesImmediatelyWhenEmpty() {
        let model = AppModel()
        let prevScenario = model.settings.activeScenario
        defer {
            if let prevScenario {
                model.applyCompressionScenario(prevScenario)
            }
            model.clearDropShelf()
        }

        model.applyCompressionScenario(.balanced)
        let podState = DropPodControllerState()

        // 1. Empty shelf -> switches immediately without confirmation
        podState.requestModeSwitch(.scenario(.messaging), model: model)
        XCTAssertNil(podState.pendingModeSwitch)
        XCTAssertEqual(model.settings.activeScenario, .messaging)

        // 2. Shelf has item -> sets pending confirmation and leaves settings untouched
        let item = HistoryItem(
            name: "photo.png",
            kind: .imageFile,
            originalBytes: 2_000_000,
            resultBytes: 500_000,
            sourceURL: URL(fileURLWithPath: "/tmp/photo.png"),
            outputURL: URL(fileURLWithPath: "/tmp/photo-compressed.png")
        )
        model.setDropShelfItemsForTesting([item])

        podState.requestModeSwitch(.scenario(.highQuality), model: model)
        XCTAssertEqual(podState.pendingModeSwitch, .scenario(.highQuality))
        XCTAssertEqual(model.settings.activeScenario, .messaging)

        // 3. Cancel clears pending state without modifying settings
        podState.cancelModeSwitch()
        XCTAssertNil(podState.pendingModeSwitch)
        XCTAssertEqual(model.settings.activeScenario, .messaging)

        // 4. Confirm with recompress=false updates settings and clears pending state
        podState.requestModeSwitch(.scenario(.highQuality), model: model)
        XCTAssertEqual(podState.pendingModeSwitch, .scenario(.highQuality))
        podState.confirmModeSwitch(recompress: false, model: model)
        XCTAssertNil(podState.pendingModeSwitch)
        XCTAssertEqual(model.settings.activeScenario, .highQuality)
        XCTAssertFalse(model.isRecompressingShelf)
    }

    func testHistoryItemRejectsTrashedURLsAndBookmarks() throws {
        XCTAssertTrue(HistoryItem.isTrashedURL(URL(fileURLWithPath: "/Users/example/.Trash/clip.mp4")))
        XCTAssertTrue(HistoryItem.isTrashedURL(URL(fileURLWithPath: "/Volumes/External/.Trashes/501/clip.mp4")))
        XCTAssertFalse(HistoryItem.isTrashedURL(URL(fileURLWithPath: "/Users/example/Desktop/clip.mp4")))
        XCTAssertFalse(HistoryItem.isTrashedURL(URL(fileURLWithPath: "/tmp/clip.mp4")))

        let trashedPathItem = HistoryItem(
            name: "trashed.mp4",
            kind: .videoFile,
            originalBytes: 1_000,
            resultBytes: 500,
            sourceURL: URL(fileURLWithPath: "/Users/example/.Trash/source.mp4"),
            outputURL: URL(fileURLWithPath: "/Users/example/.Trash/output.mp4")
        )
        XCTAssertNil(trashedPathItem.resolvedSourceURL)
        XCTAssertNil(trashedPathItem.resolvedOutputURL)

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("DropSqueezeTrashTest-\(UUID().uuidString)", isDirectory: true)
        let activeDir = tempRoot.appendingPathComponent("Active", isDirectory: true)
        let simulatedTrashDir = tempRoot.appendingPathComponent(".Trash", isDirectory: true)
        try fm.createDirectory(at: activeDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: simulatedTrashDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let activeFile = activeDir.appendingPathComponent("clip.mp4")
        try Data("video-bytes".utf8).write(to: activeFile)

        let liveItem = HistoryItem(
            name: "clip.mp4",
            kind: .videoFile,
            originalBytes: 1_000,
            resultBytes: 500,
            outputURL: activeFile
        )
        XCTAssertNotNil(liveItem.outputBookmarkData)
        XCTAssertEqual(liveItem.resolvedOutputURL?.standardizedFileURL, activeFile.standardizedFileURL)

        let movedToTrashFile = simulatedTrashDir.appendingPathComponent("clip.mp4")
        try fm.moveItem(at: activeFile, to: movedToTrashFile)

        XCTAssertNil(liveItem.resolvedOutputURL)
    }

    func testCacheManagerRemoveEmptyCompressedDirectoriesOnlyRemovesDirectBoundarySubfolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DropSqueezeCacheBoundaryTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // User-named "Compressed" directory without a matching folder-drop boundary must NOT be deleted.
        let userCompressedDir = root.appendingPathComponent("Compressed", isDirectory: true)
        try fm.createDirectory(at: userCompressedDir, withIntermediateDirectories: true)
        let userFile = userCompressedDir.appendingPathComponent("output.png")
        try Data("x".utf8).write(to: userFile)
        try fm.removeItem(at: userFile)

        CacheManager.removeEmptyCompressedDirectories(containing: userFile, stopAt: nil)
        XCTAssertTrue(fm.fileExists(atPath: userCompressedDir.path))

        // Direct "Compressed" subfolder inside a dropped directory boundary MUST be deleted when empty.
        let droppedDir = root.appendingPathComponent("DroppedFolder", isDirectory: true)
        let nestedDir = droppedDir.appendingPathComponent("Compressed/Sub", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("photo.png")
        try Data("x".utf8).write(to: nestedFile)
        try fm.removeItem(at: nestedFile)

        CacheManager.removeEmptyCompressedDirectories(containing: nestedFile, stopAt: droppedDir)
        XCTAssertFalse(fm.fileExists(atPath: droppedDir.appendingPathComponent("Compressed").path))
        XCTAssertTrue(fm.fileExists(atPath: droppedDir.path))
    }

    func testSidecarOutputPublishCrossDirectoryAndNFDFilenameBudget() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DropSqueezeSidecarTest-\(UUID().uuidString)", isDirectory: true)
        let srcDir = root.appendingPathComponent("Src", isDirectory: true)
        let destDir = root.appendingPathComponent("Dest", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Pre-existing collision in destDir.
        try Data("existing".utf8).write(to: destDir.appendingPathComponent("photo.jpg"))
        let stagedFile = srcDir.appendingPathComponent("temp.jpg")
        try Data("new-jpg".utf8).write(to: stagedFile)

        let published = try SidecarOutput.publish(stagedFile, to: destDir, stem: "photo", tag: "", extension: "jpg")
        XCTAssertEqual(published.deletingLastPathComponent().standardizedFileURL, destDir.standardizedFileURL)
        XCTAssertEqual(published.lastPathComponent, "photo-2.jpg")
        XCTAssertEqual(try Data(contentsOf: destDir.appendingPathComponent("photo.jpg")), Data("existing".utf8))

        // NFD-expanding Hangul stem exceeding 255 NFD UTF-8 bytes must succeed without ENAMETOOLONG.
        let hangulStem = String(repeating: "가", count: 80)
        let nfdTemp = srcDir.appendingPathComponent("nfd.png")
        try Data("png".utf8).write(to: nfdTemp)
        let nfdPublished = try SidecarOutput.publish(nfdTemp, to: destDir, stem: hangulStem, tag: "-compressed", extension: "png")
        XCTAssertTrue(fm.fileExists(atPath: nfdPublished.path))
        XCTAssertLessThanOrEqual(nfdPublished.lastPathComponent.decomposedStringWithCanonicalMapping.utf8.count, 255)
    }

    @MainActor
    func testGlobalHotKeyManagerDisabledAndSuspendedReportNoConflicts() {
        let manager = GlobalHotKeyManager(onStandardClipboardCompress: {}, onToggleDropZone: {})
        defer { manager.stop() }

        let disabledResult = manager.apply(
            enabled: false,
            toggleDropZone: .defaultToggleDropZone,
            compressClipboard: .defaultCompressClipboard
        )
        XCTAssertTrue(disabledResult.toggleDropZoneRegistered)
        XCTAssertTrue(disabledResult.compressClipboardRegistered)

        manager.setSuspended(true)
        let suspendedResult = manager.apply(
            enabled: true,
            toggleDropZone: .defaultToggleDropZone,
            compressClipboard: .defaultCompressClipboard
        )
        XCTAssertTrue(suspendedResult.toggleDropZoneRegistered)
        XCTAssertTrue(suspendedResult.compressClipboardRegistered)
    }

    @MainActor
    func testRulesSettingsVideoAudioClearsScenarioAndAffectsProfileMatch() {
        let suiteName = "DropSqueezeRulesAudioTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = RulesSettings(defaults: defaults)
        settings.applyScenario(.silentTutorial)
        XCTAssertEqual(settings.activeScenario, .silentTutorial)
        XCTAssertFalse(settings.videoIncludesAudio)

        settings.setVideoIncludesAudio(true)
        XCTAssertNil(settings.activeScenario)
    }

    @MainActor
    func testRevealTargetSelectsFilesOrOpensCommonProcessedFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DropSqueezeRevealTarget-\(UUID().uuidString)", isDirectory: true)
        let album = root.appendingPathComponent("Album", isDirectory: true)
        let compressedSub1 = album.appendingPathComponent("Compressed/sub1", isDirectory: true)
        let compressedSub2 = album.appendingPathComponent("Compressed/sub2", isDirectory: true)
        let inPlaceSub1 = album.appendingPathComponent("sub1", isDirectory: true)
        let inPlaceSub2 = album.appendingPathComponent("sub2", isDirectory: true)
        let dirA = root.appendingPathComponent("DirA", isDirectory: true)
        let dirB = root.appendingPathComponent("DirB", isDirectory: true)

        for dir in [compressedSub1, compressedSub2, inPlaceSub1, inPlaceSub2, dirA, dirB] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }

        let singleFile = dirA.appendingPathComponent("single.png")
        let sameDirA = dirA.appendingPathComponent("a.png")
        let sameDirB = dirA.appendingPathComponent("b.png")
        let compFile1 = compressedSub1.appendingPathComponent("a.png")
        let compFile2 = compressedSub2.appendingPathComponent("b.png")
        let inPlaceFile1 = inPlaceSub1.appendingPathComponent("a.png")
        let inPlaceFile2 = inPlaceSub2.appendingPathComponent("b.png")
        let dirBFile = dirB.appendingPathComponent("b.png")

        for file in [singleFile, sameDirA, sameDirB, compFile1, compFile2, inPlaceFile1, inPlaceFile2, dirBFile] {
            try Data("x".utf8).write(to: file)
        }

        // 1. Single file -> selectFiles
        XCTAssertEqual(
            AppModel.revealTarget(for: [singleFile], scopedDirectories: [], outputFolderURL: nil, stagingDirectory: nil),
            .selectFiles([singleFile.standardizedFileURL])
        )

        // 2. Multiple files in same parent directory -> selectFiles
        XCTAssertEqual(
            AppModel.revealTarget(for: [sameDirA, sameDirB], scopedDirectories: [], outputFolderURL: nil, stagingDirectory: nil),
            .selectFiles([sameDirA.standardizedFileURL, sameDirB.standardizedFileURL])
        )

        // 3. Multiple files in nested subdirectories of a dropped folder (Compressed/) -> openDirectory(Album/Compressed)
        XCTAssertEqual(
            AppModel.revealTarget(
                for: [compFile1, compFile2],
                scopedDirectories: [album],
                outputFolderURL: nil,
                stagingDirectory: nil
            ),
            .openDirectory(album.appendingPathComponent("Compressed", isDirectory: true).standardizedFileURL)
        )

        // 4. Multiple files replaced in-place across nested subdirectories -> openDirectory(Album)
        XCTAssertEqual(
            AppModel.revealTarget(
                for: [inPlaceFile1, inPlaceFile2],
                scopedDirectories: [album],
                outputFolderURL: nil,
                stagingDirectory: nil
            ),
            .openDirectory(album.standardizedFileURL)
        )

        // 5. Multiple files in unrelated directories with no shared scoped/output/staging root -> selectFiles
        XCTAssertEqual(
            AppModel.revealTarget(
                for: [sameDirA, dirBFile],
                scopedDirectories: [],
                outputFolderURL: nil,
                stagingDirectory: nil
            ),
            .selectFiles([sameDirA.standardizedFileURL, dirBFile.standardizedFileURL])
        )
    }

    @MainActor
    func testFileDragOverlayClickVsDragHandling() throws {
        let view = FileDragOverlayNSView(frame: NSRect(x: 0, y: 0, width: 200, height: 48))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 48),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.urls = [URL(fileURLWithPath: "/tmp/nonexistent-test.png")]

        var clickCount = 0
        view.onClick = { clickCount += 1 }
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))

        let insideDown = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 50, y: 24),
            modifierFlags: [],
            timestamp: 1.0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ))
        let insideUp = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 52, y: 25),
            modifierFlags: [],
            timestamp: 1.05,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0.0
        ))
        view.mouseDown(with: insideDown)
        view.mouseUp(with: insideUp)
        XCTAssertEqual(clickCount, 1)

        let outsideUp = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 260, y: 24),
            modifierFlags: [],
            timestamp: 2.05,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 4,
            clickCount: 1,
            pressure: 0.0
        ))
        view.mouseDown(with: insideDown)
        view.mouseUp(with: outsideUp)
        XCTAssertEqual(clickCount, 1)
    }
}
