import AppKit
import SwiftUI
import XCTest
@testable import DropSqueeze

final class LocalizationScreenshotTests: XCTestCase {

    @MainActor
    func testExplicitLanguageUsesRequestedResourceBundle() {
        let manager = LocalizationManager.shared
        let previous = manager.currentLanguage
        defer { manager.currentLanguage = previous }
        manager.currentLanguage = .en

        XCTAssertEqual(manager.tr("选择一个视频", lang: .zhHans), "选择一个视频")
        XCTAssertEqual(manager.tr("选择一个视频", lang: .zhHant), "選擇影片")
        XCTAssertEqual(manager.tr("选择一个视频", lang: .en), "Select a video")
        XCTAssertEqual(manager.tr("选择一个视频", lang: .ja), "動画を選択")
        XCTAssertEqual(manager.tr("已导出：%@", lang: .ja, args: ["sample.mov"]), "書き出し完了：sample.mov")
    }

    @MainActor
    func testSettingsAndPaywallUseSelectedLanguage() {
        let manager = LocalizationManager.shared
        let previous = manager.currentLanguage
        defer { manager.currentLanguage = previous }
        manager.currentLanguage = .en

        XCTAssertEqual(L10n.tr(VideoOutputPreset.standard720p.title), "Standard · 720p")
        XCTAssertEqual(L10n.tr(CompressionScenario.messaging.title), "Chat sharing")
        XCTAssertEqual(L10n.tr(FolderWatchScope.images.title), "All images")
        XCTAssertEqual(PaywallReason.feature(.fileWebPOutput).localizedTitle, "Unlock: Output files as WebP")

        manager.currentLanguage = .ja
        XCTAssertEqual(L10n.tr("最高 %d fps", 30), "最大 30 fps")
        XCTAssertEqual(L10n.tr(FolderWatchScope.images.title), "すべての画像")
        XCTAssertEqual(L10n.tr("每 %d 个月自动续费", 3), "3か月ごとに自動更新")
    }

    @MainActor
    func testKnownProductCopyFollowsSelectedLanguage() {
        let manager = LocalizationManager.shared
        let previous = manager.currentLanguage
        defer { manager.currentLanguage = previous }
        for (language, annual, lifetime) in [
            (AppLanguage.zhHans, "Pro 年度订阅", "Pro 终身买断"),
            (.zhHant, "Pro 年度訂閱", "Pro 終身買斷"),
            (.en, "Pro annual subscription", "Pro lifetime purchase"),
            (.ja, "Pro 年間サブスクリプション", "Pro 買い切り")
        ] {
            manager.currentLanguage = language
            XCTAssertEqual(ProProductID.localizedName(ProProductID.annual), annual)
            XCTAssertEqual(ProProductID.localizedName(ProProductID.lifetime), lifetime)
            XCTAssertNotNil(ProProductID.localizedDescription(ProProductID.annual))
            XCTAssertNotNil(ProProductID.localizedDescription(ProProductID.lifetime))
        }
        XCTAssertNil(ProProductID.localizedName("unknown.product"))
        XCTAssertNil(ProProductID.localizedDescription("unknown.product"))
    }

    func testLocalStoreKitFixtureContainsFourProductLocalizations() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Localization", withExtension: "storekit"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        let products = try XCTUnwrap(root["products"] as? [[String: Any]])
        let groups = try XCTUnwrap(root["subscriptionGroups"] as? [[String: Any]])
        let subscriptions = try XCTUnwrap(groups.first?["subscriptions"] as? [[String: Any]])
        let entries = products + subscriptions
        XCTAssertEqual(Set(entries.compactMap { $0["productID"] as? String }), Set(ProProductID.all))
        for entry in entries {
            let localizations = try XCTUnwrap(entry["localizations"] as? [[String: String]])
            XCTAssertEqual(Set(localizations.compactMap { $0["locale"] }), Set(["zh_CN", "zh_TW", "en_US", "ja_JP"]))
            XCTAssertTrue(localizations.allSatisfy { !($0["displayName"] ?? "").isEmpty && !($0["description"] ?? "").isEmpty })
        }
    }

    @MainActor
    func testCurrentStatusUpdatesWhenLanguageChanges() {
        let manager = LocalizationManager.shared
        let previousLanguage = manager.currentLanguage
        let model = AppModel()
        let previousPreset = model.settings.videoOutputPreset
        defer {
            model.setVideoOutputPreset(previousPreset)
            manager.currentLanguage = previousLanguage
        }

        manager.currentLanguage = .en
        model.setVideoOutputPreset(.standard720p)
        XCTAssertEqual(model.statusMessage, "Video output preset set to: Standard · 720p")
        manager.currentLanguage = .ja
        XCTAssertEqual(model.statusMessage, "動画出力プリセットを設定しました：標準 · 720p")
        manager.currentLanguage = .zhHant
        XCTAssertEqual(model.statusMessage, "影片輸出預設已設為：標準 · 720p")
    }

    @MainActor
    func testSingularCountsInEnglish() {
        let manager = LocalizationManager.shared
        let previous = manager.currentLanguage
        defer { manager.currentLanguage = previous }
        manager.currentLanguage = .en
        XCTAssertEqual(L10n.tr("1 项"), "1 item")
        XCTAssertEqual(L10n.tr("约 1 张"), "~1 photo")
        XCTAssertEqual(L10n.tr("队列中还有 1 个文件"), "1 file remaining in queue")
        let item = ClipboardCollectionItem(content: .files(urls: [URL(fileURLWithPath: "/tmp/test.png")]))
        XCTAssertEqual(item.detail, "1 file")
        let details = MediaTechnicalDetails(format: "PDF", width: nil, height: nil, framesPerSecond: nil,
                                            videoCodec: nil, audioTrackCount: nil, pageCount: 1)
        XCTAssertEqual(details.summary, "PDF · 1 page")
    }

    @MainActor
    func testBackgroundErrorsFollowAppLanguage() async {
        let manager = LocalizationManager.shared
        let previous = manager.currentLanguage
        defer { manager.currentLanguage = previous }

        for (language, expected) in [
            (AppLanguage.zhHans, "无法读取图片"),
            (.zhHant, "無法讀取圖片"),
            (.en, "Could not read image"),
            (.ja, "画像を読み込めません")
        ] {
            manager.currentLanguage = language
            let result = await Task.detached { ImageCompressionError.unreadableImage.localizedDescription }.value
            XCTAssertEqual(result, expected, "Incorrect background error in \(language.rawValue)")
        }
        manager.currentLanguage = .en
        XCTAssertEqual(GIFGenerationError.readerUnavailable("无法读取视频画面").localizedDescription,
                       "Could not read video frames")
        XCTAssertEqual(AudioExtractionError.exportFailed("system error").localizedDescription, "system error")
        XCTAssertEqual(ShortcutCompressionError.batchRequiresPro.localizedDescription,
                       "Batch compression in Shortcuts requires DropSqueeze Pro.")
        XCTAssertEqual(L10n.tr("每月自动续费"), "Renews monthly")
        XCTAssertEqual(L10n.tr("每 %d 个月自动续费", 3), "Renews every 3 months")
    }

    func testAllLanguageBundlesContainTheSameKeys() throws {
        var reference: Set<String>?
        let formatPattern = try NSRegularExpression(pattern: #"(?<!%)%(?!%)(?:[0-9]+\$)?[0-9]*(?:\.[0-9]+)?[@diuf]"#)
        func placeholders(_ value: String) -> [String] {
            let range = NSRange(value.startIndex..., in: value)
            return formatPattern.matches(in: value, range: range).compactMap { match in
                Range(match.range, in: value).map { String(value[$0]) }
            }
        }
        for language in AppLanguage.allCases {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language.rawValue, ofType: "lproj"))
            let url = URL(fileURLWithPath: path).appendingPathComponent("Localizable.strings")
            let strings = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            XCTAssertTrue(strings.values.allSatisfy { !$0.isEmpty }, "Empty translation in \(language.rawValue)")
            for (key, value) in strings where !placeholders(key).isEmpty {
                XCTAssertEqual(placeholders(value), placeholders(key), "Format arguments differ for \(key) in \(language.rawValue)")
            }
            if let reference {
                XCTAssertEqual(Set(strings.keys), reference, "Key mismatch in \(language.rawValue)")
            } else {
                reference = Set(strings.keys)
            }
            for (key, translations) in LocalizedStringsTable.table {
                XCTAssertEqual(strings[key], translations[language], "Resource and in-memory translation differ for \(key) in \(language.rawValue)")
            }
        }
        for (key, translations) in LocalizedStringsTable.table {
            for language in AppLanguage.allCases {
                let value = try XCTUnwrap(translations[language], "Missing \(language.rawValue) translation for \(key)")
                XCTAssertFalse(value.isEmpty, "Empty \(language.rawValue) translation for \(key)")
                if !placeholders(key).isEmpty {
                    XCTAssertEqual(placeholders(value), placeholders(key), "Format arguments differ for \(key) in \(language.rawValue)")
                }
            }
        }
    }

    func testPreferredLanguageUsesSavedChoiceOrSystemLanguage() throws {
        let suite = "DropSqueezeTests.language.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["zh-MO"]), .zhHant)
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["zh-Hans-CN"]), .zhHans)
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["ja-JP"]), .ja)
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["en-US"]), .en)
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["nl-NL", "ja-JP", "en-US"]), .ja)
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["nl-NL"]), .en)
        defaults.set("en", forKey: "DropSqueeze.AppLanguage")
        XCTAssertEqual(AppLanguage.preferred(defaults: defaults, preferredLanguages: ["ja-JP"]), .en)
    }

    @MainActor
    func testGenerateScreenshotsForAll10Languages() throws {
        let previousLanguage = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = previousLanguage }
        let fileManager = FileManager.default
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DropSqueezeScreenshots-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        print("[SCREENSHOTS_OUTPUT_DIR] \(tempDir.path)")

        let languages: [AppLanguage] = [
            .zhHans,
            .zhHant,
            .en,
            .ja,
            .ko,
            .de,
            .fr,
            .esES,
            .it,
            .ptBR
        ]

        let suiteName = "DropSqueezeTests.i18n.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = AppModel()

        let mockItem = HistoryItem(
            name: "Demo_Screen_Recording_2026.mp4",
            kind: .videoFile,
            originalBytes: 28_400_000,
            resultBytes: 6_200_000
        )

        for lang in languages {
            LocalizationManager.shared.currentLanguage = lang

            let langDir = tempDir.appendingPathComponent(lang.rawValue)
            try fileManager.createDirectory(at: langDir, withIntermediateDirectories: true)

            // 1. MenuBar Overview
            let overview = MenuBarView(model: model)
                .frame(width: 380, height: 580)
            renderAndSave(view: overview, size: CGSize(width: 380, height: 580), to: langDir.appendingPathComponent("01_overview.png"))

            // 2. Drop Zone Panel
            let dropZone = DropZoneView(model: model, onClose: {})
                .frame(width: 320, height: 174)
            renderAndSave(view: dropZone, size: CGSize(width: 320, height: 174), to: langDir.appendingPathComponent("02_dropzone.png"))

            // 3. Floating Pill HUD
            let pill = FloatingPillView(model: model, onClose: {})
                .frame(width: 420, height: 56)
            renderAndSave(view: pill, size: CGSize(width: 420, height: 56), to: langDir.appendingPathComponent("03_floating_pill.png"))

            // 4. Output Comparison
            let comparison = OutputComparisonView(item: mockItem)
                .frame(width: 840, height: 520)
            renderAndSave(view: comparison, size: CGSize(width: 840, height: 520), to: langDir.appendingPathComponent("04_comparison.png"))

            // 5. Savings Card Graphic
            let savingsCard = SavingsCardGraphic(model: model)
                .frame(width: 400, height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            renderAndSave(view: savingsCard, size: CGSize(width: 400, height: 260), to: langDir.appendingPathComponent("05_savings_card.png"))

            // 6. Paywall View
            let paywall = PaywallView(model: model, purchaseManager: model.purchaseManager, onClose: {})
                .frame(width: 440, height: 560)
            renderAndSave(view: paywall, size: CGSize(width: 440, height: 560), to: langDir.appendingPathComponent("06_paywall.png"))

            // 7. Settings View (Direct)
            let settings = SettingsView(model: model, settings: model.settings, purchaseManager: model.purchaseManager)
                .frame(width: 380, height: 580)
            renderAndSave(view: settings, size: CGSize(width: 380, height: 580), to: langDir.appendingPathComponent("07_settings.png"))

            let fullSettings = SettingsView(model: model, settings: model.settings, purchaseManager: model.purchaseManager)
                .frame(width: 380, height: 3000)
            renderAndSave(view: fullSettings, size: CGSize(width: 380, height: 3000), to: langDir.appendingPathComponent("08_settings_full.png"))
            renderAndSave(view: PrivacyPolicyView(), size: CGSize(width: 460, height: 440), to: langDir.appendingPathComponent("09_privacy.png"))
            renderAndSave(view: VideoQuickEditView(model: model), size: CGSize(width: 720, height: 760), to: langDir.appendingPathComponent("10_video_quick_edit.png"))
            let mockFolder = MonitoredFolder(id: UUID(), path: "/Users/lee/Pictures/Screenshots")
            renderAndSave(
                view: FolderRuleEditor(model: model, folder: mockFolder, initiallyExpanded: true)
                    .padding(12)
                    .frame(width: 380, height: 1100, alignment: .topLeading),
                size: CGSize(width: 380, height: 1100),
                to: langDir.appendingPathComponent("11_folder_rule_editor.png")
            )
        }

        // Assert all 10 language directories exist with 10 screenshots each
        let filenames = ["01_overview.png", "02_dropzone.png", "03_floating_pill.png", "04_comparison.png",
                         "05_savings_card.png", "06_paywall.png", "07_settings.png", "08_settings_full.png",
                         "09_privacy.png", "10_video_quick_edit.png", "11_folder_rule_editor.png"]
        for lang in languages {
            let langDir = tempDir.appendingPathComponent(lang.rawValue)
            XCTAssertTrue(fileManager.fileExists(atPath: langDir.path), "Directory must exist for \(lang.rawValue)")
            for filename in filenames {
                let filePath = langDir.appendingPathComponent(filename).path
                XCTAssertTrue(fileManager.fileExists(atPath: filePath), "Screenshot \(filename) must exist for \(lang.rawValue)")
            }
        }
    }

    @MainActor
    private func renderAndSave<V: View>(view: V, size: CGSize, to destinationURL: URL) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let darkBg = NSColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1.0)
        window.backgroundColor = darkBg
        window.appearance = NSAppearance(named: .darkAqua)

        let wrapped = view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: darkBg))
            .preferredColorScheme(.dark)

        let hostingView = NSHostingView(rootView: wrapped)
        hostingView.frame = NSRect(origin: .zero, size: size)
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()

        guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            return
        }
        rep.size = size
        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return
        }
        try? pngData.write(to: destinationURL)
    }
}
