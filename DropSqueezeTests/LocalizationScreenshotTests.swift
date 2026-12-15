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
        let expectations: [(AppLanguage, String, String)] = [
            (.zhHans, "Pro 年度订阅", "Pro 终身买断"),
            (.zhHant, "Pro 年度訂閱", "Pro 終身買斷"),
            (.en, "Pro annual subscription", "Pro lifetime purchase"),
            (.ja, "Pro 年間サブスクリプション", "Pro 買い切り"),
            (.ko, "Pro 연간 구독", "Pro 평생 구매"),
            (.de, "Pro-Jahresabonnement", "Pro-Dauerkauf"),
            (.fr, "Abonnement annuel Pro", "Achat définitif Pro"),
            (.esES, "Suscripción anual Pro", "Compra de por vida Pro"),
            (.it, "Abbonamento annuale Pro", "Acquisto Pro a vita"),
            (.ptBR, "Assinatura anual Pro", "Compra vitalícia Pro")
        ]
        for (language, annual, lifetime) in expectations {
            manager.currentLanguage = language
            XCTAssertEqual(ProProductID.localizedName(ProProductID.annual), annual)
            XCTAssertEqual(ProProductID.localizedName(ProProductID.lifetime), lifetime)
            XCTAssertNotNil(ProProductID.localizedDescription(ProProductID.annual))
            XCTAssertNotNil(ProProductID.localizedDescription(ProProductID.lifetime))
        }
        XCTAssertNil(ProProductID.localizedName("unknown.product"))
        XCTAssertNil(ProProductID.localizedDescription("unknown.product"))
    }

    @MainActor
    func testLocalStoreKitFixtureContainsAllTenProductLocalizations() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Localization", withExtension: "storekit"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        let products = try XCTUnwrap(root["products"] as? [[String: Any]])
        let groups = try XCTUnwrap(root["subscriptionGroups"] as? [[String: Any]])
        let subscriptions = try XCTUnwrap(groups.first?["subscriptions"] as? [[String: Any]])
        let entries = products + subscriptions
        XCTAssertEqual(Set(entries.compactMap { $0["productID"] as? String }), Set(ProProductID.all))
        let localeToLanguage: [String: AppLanguage] = [
            "zh_CN": .zhHans, "zh_TW": .zhHant, "en_US": .en, "ja_JP": .ja,
            "ko_KR": .ko, "de_DE": .de, "fr_FR": .fr, "es_ES": .esES, "it_IT": .it, "pt_BR": .ptBR
        ]
        let manager = LocalizationManager.shared
        for entry in entries {
            let productID = try XCTUnwrap(entry["productID"] as? String)
            let localizations = try XCTUnwrap(entry["localizations"] as? [[String: String]])
            XCTAssertEqual(Set(localizations.compactMap { $0["locale"] }), Set(localeToLanguage.keys))
            let nameKey = productID == ProProductID.annual ? "Pro 年度订阅" : "Pro 终身买断"
            let descriptionKey = productID == ProProductID.annual ? "订阅期间享有全部 Pro 功能。" : "一次购买，永久享有全部 Pro 功能。"
            for (locale, language) in localeToLanguage {
                let entry = try XCTUnwrap(localizations.first { $0["locale"] == locale })
                XCTAssertEqual(entry["displayName"], manager.tr(nameKey, lang: language), "Fixture name mismatch for \(locale)")
                XCTAssertEqual(entry["description"], manager.tr(descriptionKey, lang: language), "Fixture description mismatch for \(locale)")
            }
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

        let fixtureSource = tempDir.appendingPathComponent("fixture-source.png")
        let fixtureOutput = tempDir.appendingPathComponent("fixture-output.png")
        try writeTestPNG(to: fixtureSource, width: 600, height: 400)
        try writeTestPNG(to: fixtureOutput, width: 420, height: 280)
        let fixturePNG = try Data(contentsOf: fixtureSource)

        let languages = AppLanguage.allCases
        let model = AppModel()
        let mockItem = HistoryItem(
            name: "Demo_Screen_Recording_2026.mp4",
            kind: .videoFile,
            originalBytes: 28_400_000,
            resultBytes: 6_200_000
        )
        let imageItem = HistoryItem(
            name: "截屏 2026-12-14 下午3.21.08.png",
            kind: .imageFile,
            originalBytes: 2_400_000,
            resultBytes: 420_000,
            sourceURL: fixtureSource,
            outputURL: fixtureOutput
        )

        for lang in languages {
            LocalizationManager.shared.currentLanguage = lang

            let langDir = tempDir.appendingPathComponent(lang.rawValue)
            try fileManager.createDirectory(at: langDir, withIntermediateDirectories: true)

            // 1. Menu bar overview (native popover size 380x530)
            renderAndSave(view: MenuBarView(model: model), size: CGSize(width: 380, height: 530), to: langDir.appendingPathComponent("01_overview.png"))

            // 2. Settings viewport / full / expanded advanced sections
            renderAndSave(view: SettingsView(model: model, settings: model.settings, purchaseManager: model.purchaseManager),
                          size: CGSize(width: 380, height: 530), to: langDir.appendingPathComponent("02_settings.png"))
            renderAndSave(view: SettingsView(model: model, settings: model.settings, purchaseManager: model.purchaseManager),
                          size: CGSize(width: 380, height: 2400), to: langDir.appendingPathComponent("03_settings_full.png"))
            renderAndSave(view: SettingsView(model: model, settings: model.settings, purchaseManager: model.purchaseManager, initiallyExpandAdvanced: true),
                          size: CGSize(width: 380, height: 3600), to: langDir.appendingPathComponent("04_settings_expanded.png"))

            // 3. Drop zone states (native 324 pt panel + 13 pt canvas padding)
            let podState = DropPodControllerState()
            renderAndSave(view: DropZoneView(model: model, podState: podState, onClose: {}),
                          size: CGSize(width: 350, height: 260), to: langDir.appendingPathComponent("05_dropzone_standby.png"))
            podState.isDropTargeted = true
            renderAndSave(view: DropZoneView(model: model, podState: podState, onClose: {}),
                          size: CGSize(width: 350, height: 280), to: langDir.appendingPathComponent("06_dropzone_drag.png"))
            podState.isDropTargeted = false
            model.setDropShelfItemsForTesting([imageItem])
            renderAndSave(view: DropZoneView(model: model, podState: podState, onClose: {}),
                          size: CGSize(width: 350, height: 260), to: langDir.appendingPathComponent("07_dropzone_single.png"))
            model.setDropShelfItemsForTesting([imageItem, mockItem])
            podState.isBatchExpanded = true
            renderAndSave(view: DropZoneView(model: model, podState: podState, onClose: {}),
                          size: CGSize(width: 350, height: 420), to: langDir.appendingPathComponent("08_dropzone_batch.png"))
            podState.pendingModeSwitch = .scenario(.highQuality)
            renderAndSave(view: DropZoneView(model: model, podState: podState, onClose: {}),
                          size: CGSize(width: 350, height: 420), to: langDir.appendingPathComponent("09_dropzone_confirm.png"))
            podState.pendingModeSwitch = nil
            podState.isBatchExpanded = false
            model.setDropShelfItemsForTesting([])

            // 4. Floating pill HUD (adaptive canvas width)
            let pillWidth = FloatingPillPanelController.canvasWidth(quickAdjust: false, hasRecognizedText: false)
            renderAndSave(view: FloatingPillView(model: model, usesCanvasPadding: true, onClose: {}),
                          size: CGSize(width: pillWidth, height: 84), to: langDir.appendingPathComponent("10_floating_pill.png"))

            // 5. Output comparison
            renderAndSave(view: OutputComparisonView(item: mockItem),
                          size: CGSize(width: 840, height: 520), to: langDir.appendingPathComponent("11_comparison.png"))

            // 6. Savings card graphic
            let savingsCard = SavingsCardGraphic(model: model)
                .frame(width: 400, height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            renderAndSave(view: savingsCard, size: CGSize(width: 400, height: 260), to: langDir.appendingPathComponent("12_savings_card.png"))

            // 7. Paywall
            renderAndSave(view: PaywallView(model: model, purchaseManager: model.purchaseManager, onClose: {}),
                          size: CGSize(width: 440, height: 560), to: langDir.appendingPathComponent("13_paywall.png"))

            // 8. Privacy & licenses
            renderAndSave(view: PrivacyPolicyView(), size: CGSize(width: 460, height: 440), to: langDir.appendingPathComponent("14_privacy.png"))
            renderAndSave(view: OpenSourceLicensesView(), size: CGSize(width: 460, height: 420), to: langDir.appendingPathComponent("15_licenses.png"))

            // 9. Video quick edit (fixed 540 pt window width)
            renderAndSave(view: VideoQuickEditView(model: model), size: CGSize(width: 540, height: 760), to: langDir.appendingPathComponent("16_video_quick_edit.png"))

            // 10. Folder rule editor
            let mockFolder = MonitoredFolder(id: UUID(), path: "/Users/lee/Pictures/Screenshots")
            renderAndSave(
                view: FolderRuleEditor(model: model, folder: mockFolder, initiallyExpanded: true)
                    .padding(14)
                    .frame(width: 380, height: 1250, alignment: .topLeading),
                size: CGSize(width: 380, height: 1250),
                to: langDir.appendingPathComponent("17_folder_rule_editor.png")
            )

            // 11. Clipboard collection item cards
            let clipboardCards = HStack(spacing: 8) {
                ClipboardCollectionItemCard(
                    item: ClipboardCollectionItem(content: .image(data: fixturePNG, typeIdentifier: "public.png")),
                    onCopy: {}, onRemove: {}
                )
                ClipboardCollectionItemCard(
                    item: ClipboardCollectionItem(content: .files(urls: [URL(fileURLWithPath: "/Users/lee/Desktop/Screenshot 2026-12-14 at 15.21.08.png")])),
                    onCopy: {}, onRemove: {}
                )
                ClipboardCollectionItemCard(
                    item: ClipboardCollectionItem(content: .files(urls: [
                        URL(fileURLWithPath: "/Users/lee/Desktop/photo.png"),
                        URL(fileURLWithPath: "/Users/lee/Desktop/clip.mov")
                    ])),
                    onCopy: {}, onRemove: {}
                )
            }
            .padding(8)
            renderAndSave(view: clipboardCards, size: CGSize(width: 600, height: 144), to: langDir.appendingPathComponent("18_clipboard_cards.png"))
        }

        let filenames = ["01_overview.png", "02_settings.png", "03_settings_full.png", "04_settings_expanded.png",
                         "05_dropzone_standby.png", "06_dropzone_drag.png", "07_dropzone_single.png",
                         "08_dropzone_batch.png", "09_dropzone_confirm.png", "10_floating_pill.png",
                         "11_comparison.png", "12_savings_card.png", "13_paywall.png", "14_privacy.png",
                         "15_licenses.png", "16_video_quick_edit.png", "17_folder_rule_editor.png", "18_clipboard_cards.png"]
        for lang in languages {
            let langDir = tempDir.appendingPathComponent(lang.rawValue)
            XCTAssertTrue(fileManager.fileExists(atPath: langDir.path), "Directory must exist for \(lang.rawValue)")
            for filename in filenames {
                let filePath = langDir.appendingPathComponent(filename).path
                XCTAssertTrue(fileManager.fileExists(atPath: filePath), "Screenshot \(filename) must exist for \(lang.rawValue)")
                let attributes = try fileManager.attributesOfItem(atPath: filePath)
                let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                XCTAssertGreaterThan(size, 2_000, "Screenshot \(filename) for \(lang.rawValue) looks empty")
            }
        }
    }

    @MainActor
    func testFixedWindowSizesFitCommonDisplayResolutions() {
        let specs: [(String, CGSize)] = [
            ("MenuBar", CGSize(width: 380, height: 530)),
            ("DropZone", CGSize(width: 350, height: 410)),
            ("FloatingPill", CGSize(width: FloatingPillPanelController.canvasWidth(quickAdjust: true, hasRecognizedText: true), height: 84)),
            ("Paywall", CGSize(width: 440, height: 560)),
            ("OutputComparison", CGSize(width: 840, height: 520)),
            ("VideoQuickEdit", CGSize(width: 540, height: 560)),
            ("Privacy", CGSize(width: 460, height: 440)),
            ("OpenSourceLicenses", CGSize(width: 460, height: 420)),
            ("SavingsCard", CGSize(width: 440, height: 390)),
            ("Settings", CGSize(width: 380, height: 530))
        ]
        let resolutions: [(String, CGSize)] = [
            ("1280x800", CGSize(width: 1280, height: 800)),
            ("1440x900", CGSize(width: 1440, height: 900)),
            ("1512x982", CGSize(width: 1512, height: 982)),
            ("1728x1117", CGSize(width: 1728, height: 1117)),
            ("1920x1080", CGSize(width: 1920, height: 1080)),
            ("2560x1440", CGSize(width: 2560, height: 1440))
        ]
        for (resolutionName, resolution) in resolutions {
            // Reserve room for the menu bar (25 pt) and the Dock/desktop margins (80 pt).
            let visible = CGSize(width: resolution.width - 16, height: resolution.height - 25 - 80)
            for (name, size) in specs {
                XCTAssertLessThanOrEqual(size.width, visible.width, "\(name) is too wide for \(resolutionName)")
                XCTAssertLessThanOrEqual(size.height, visible.height, "\(name) is too tall for \(resolutionName)")
            }
        }
    }

    @MainActor
    func testLocalizedLabelsFitAdaptiveLayoutsAcrossAllLanguages() {
        let manager = LocalizationManager.shared
        let previous = manager.currentLanguage
        defer { manager.currentLanguage = previous }

        // Drop zone mode strip: 324 pt panel - 2x13 body padding - 2x3 strip padding - 3 pt gap, two columns.
        let dropZoneColumnWidth: CGFloat = (324 - 26 - 6 - 3) / 2
        let dropZoneQuickTextWidth = dropZoneColumnWidth - 8
        let dropZoneMenuTextWidth = dropZoneColumnWidth - 8 - 2.5 - 6
        // Quick edit uses a 540 pt window with 18 pt padding and three stacked tabs.
        let quickEditTabTextWidth: CGFloat = 150
        let quickEditMainButtonBudget: CGFloat = 504 - 70 - 10
        // Advanced settings menu pickers span a 332 pt card interior.
        let settingsPickerTextBudget: CGFloat = 290

        var imageFormatTitles: [String] = []
        var imageResizeTitles: [String] = []
        var pngModeTitles: [String] = []
        var videoPresetTitles: [String] = []
        var videoCodecTitles: [String] = []
        var videoBitrateTitles: [String] = []
        var frameRateTitles: [String] = []

        for lang in AppLanguage.allCases {
            manager.currentLanguage = lang
            let tag = lang.rawValue

            // Drop zone mode strip labels
            for key in ["均衡", "更小", "高画质"] {
                let width = measuredWidth(manager.tr(key, lang: lang), size: 10.5, weight: .medium)
                XCTAssertLessThanOrEqual(width, dropZoneQuickTextWidth, "Drop zone mode '\(key)' overflows in \(tag)")
            }
            let customWidth = measuredWidth(manager.tr("自定义", lang: lang), size: 10.5, weight: .semibold)
            XCTAssertLessThanOrEqual(customWidth, dropZoneMenuTextWidth, "Drop zone custom mode label overflows in \(tag)")

            // Comparison segmented picker (240 pt wide, two segments)
            for key in ["卷帘对比", "并排对比"] {
                let width = measuredWidth(manager.tr(key, lang: lang), size: 12)
                XCTAssertLessThanOrEqual(width + 16, 240 / 2, "Comparison mode '\(key)' overflows in \(tag)")
            }

            // Quick edit stacked tabs (two lines allowed) and primary action button
            for action in VideoQuickEditAction.allCases {
                let title = manager.tr(
                    action == .compressClip ? "压缩所选片段" : (action == .gif ? "导出 GIF" : "提取 M4A 音频"),
                    lang: lang
                )
                XCTAssertLessThanOrEqual(
                    measuredHeight(title, size: 10.5, weight: .semibold, width: quickEditTabTextWidth), 28,
                    "Quick edit tab '\(title)' needs more than two lines in \(tag)"
                )
                XCTAssertLessThanOrEqual(
                    measuredWidth(title, size: 12, weight: .semibold) + 16 + 6 + 26, quickEditMainButtonBudget,
                    "Quick edit primary button '\(title)' overflows in \(tag)"
                )
            }

            // Settings advanced fields and pickers
            XCTAssertLessThanOrEqual(measuredWidth(manager.tr("留空关闭", lang: lang), size: 11) + 18, 192, "Image size placeholder clipped in \(tag)")
            XCTAssertLessThanOrEqual(measuredWidth(manager.tr("留空使用预设", lang: lang), size: 11) + 18, 160, "Video size placeholder clipped in \(tag)")
            XCTAssertLessThanOrEqual(measuredWidth(manager.tr("不限", lang: lang), size: 11) + 18, 92, "Folder rule limit placeholder clipped in \(tag)")
            XCTAssertLessThanOrEqual(measuredWidth(manager.tr("方案名称（例如：微信公众号图）", lang: lang), size: 11) + 18, 332, "Profile placeholder clipped in \(tag)")

            imageFormatTitles.append(contentsOf: ImageFileOutputFormat.allCases.map { manager.tr($0.title, lang: lang) })
            imageResizeTitles.append(contentsOf: ImageResizePreset.allCases.map { manager.tr($0.title, lang: lang) })
            pngModeTitles.append(contentsOf: PNGOptimizationMode.allCases.map { manager.tr($0.title, lang: lang) })
            videoPresetTitles.append(contentsOf: VideoOutputPreset.allCases.map { manager.tr($0.title, lang: lang) })
            videoCodecTitles.append(contentsOf: VideoCodecPreference.allCases.map { manager.tr($0.title, lang: lang) })
            videoBitrateTitles.append(contentsOf: VideoBitrateTarget.allCases.map { manager.tr($0.title, lang: lang) })
            frameRateTitles.append(manager.tr("保持原帧率", lang: lang))
            frameRateTitles.append(contentsOf: VideoFrameRate.allCases.filter { $0 != .original }.map {
                manager.tr("最高 %d fps", lang: lang, args: [$0.rawValue])
            })

            // Confirmation overlay buttons (276 pt overlay, 24 pt inner padding)
            let cancelWidth = measuredWidth(manager.tr("取消", lang: lang), size: 10, weight: .medium) + 14
            let switchOnlyWidth = measuredWidth(manager.tr("仅切换", lang: lang), size: 10, weight: .medium) + 14
            XCTAssertLessThanOrEqual(cancelWidth + switchOnlyWidth + 6 + 4, 252, "Drop zone confirmation row overflows in \(tag)")

            // Clipboard card button wraps within two lines and card title fits three lines
            for key in ["放回剪贴板", "已拷贝"] {
                XCTAssertLessThanOrEqual(
                    measuredHeight(manager.tr(key, lang: lang), size: 10, weight: .medium, width: 128), 26,
                    "Clipboard button '\(key)' needs more than two lines in \(tag)"
                )
            }
            let imageCardItem = ClipboardCollectionItem(content: .image(data: Data([0x89]), typeIdentifier: "public.png"))
            XCTAssertLessThanOrEqual(
                measuredHeight(imageCardItem.displayName, size: 9, weight: .medium, width: 100), 26,
                "Clipboard image card title needs more than two lines in \(tag): \(imageCardItem.displayName)"
            )

            // Floating pill adaptive width keeps title + savings badge readable
            let fullPillWidth = FloatingPillPanelController.canvasWidth(quickAdjust: true, hasRecognizedText: true)
            let availableForTitle = fullPillWidth - 56 - 28 - 50 - 94 - 128 - 20
            let titleWidth = measuredWidth(manager.tr("压缩完成", lang: lang), size: 11, weight: .bold)
            XCTAssertLessThanOrEqual(titleWidth + 62, availableForTitle, "Floating pill title overflows in \(tag)")
        }

        for title in imageFormatTitles + imageResizeTitles + pngModeTitles + videoPresetTitles + videoCodecTitles + videoBitrateTitles + frameRateTitles {
            XCTAssertLessThanOrEqual(measuredWidth(title, size: 11), settingsPickerTextBudget, "Settings picker value overflows: \(title)")
        }
    }

    @MainActor
    private func measuredWidth(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width
    }

    @MainActor
    private func measuredHeight(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, width: CGFloat) -> CGFloat {
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)])
        return ceil(attributed.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
    }

    @MainActor
    private func writeTestPNG(to url: URL, width: Int, height: Int) throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedRed: 0.12, green: 0.42, blue: 0.82, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor.white.withAlphaComponent(0.75).setFill()
        for y in stride(from: 30, to: height, by: 50) {
            NSRect(x: 24, y: y, width: width - 48, height: 3).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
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
            .frame(width: size.width, height: size.height, alignment: .topLeading)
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
