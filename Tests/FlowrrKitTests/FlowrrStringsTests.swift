import XCTest
@testable import FlowrrKit

final class FlowrrStringsTests: XCTestCase {
    func testSystemLanguagePrefersExplicitScriptOverChineseRegion() {
        XCTAssertEqual(FlowrrLanguage.bestMatch(for: "zh-TW"), .traditionalChinese)
        XCTAssertEqual(FlowrrLanguage.bestMatch(for: "zh-Hans-HK"), .simplifiedChinese)
        XCTAssertEqual(FlowrrLanguage.bestMatch(for: "zh_Hant_CN"), .traditionalChinese)
        XCTAssertEqual(FlowrrLanguage.bestMatch(for: "zh-CN"), .simplifiedChinese)
        XCTAssertEqual(FlowrrLanguage.bestMatch(for: "en-GB"), .english)
        XCTAssertEqual(FlowrrLanguage.bestMatch(for: "fr"), .english)
    }

    func testSystemLanguageFindsFirstSupportedPreference() {
        XCTAssertEqual(FlowrrLanguage.supportedMatch(for: ["fr-FR", "zh-Hant-TW", "en-US"]), .traditionalChinese)
        XCTAssertEqual(FlowrrLanguage.supportedMatch(for: ["en-US", "zh-Hans"]), .english)
        XCTAssertEqual(FlowrrLanguage.supportedMatch(for: ["fr-FR", "ja-JP"]), .english)
    }

    func testNativeLanguagePreferenceIsAppliedAndReleasedByFlowrrOnly() throws {
        let domain = "app.flowrr.language-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        func native() -> [String]? {
            defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String]
        }

        defaults.set(["zh-Hant"], forKey: "AppleLanguages")
        AppLocalization.updateNativeLanguage(.system, defaults: defaults)
        XCTAssertEqual(native(), ["zh-Hant"])

        AppLocalization.updateNativeLanguage(.simplifiedChinese, defaults: defaults)
        XCTAssertEqual(native(), ["zh-Hans"])
        AppLocalization.updateNativeLanguage(.system, defaults: defaults)
        XCTAssertNil(native())

        AppLocalization.updateNativeLanguage(.simplifiedChinese, defaults: defaults)
        defaults.set(["en"], forKey: "AppleLanguages")
        AppLocalization.updateNativeLanguage(.system, defaults: defaults)
        XCTAssertEqual(native(), ["en"])
    }

    @MainActor
    func testLanguageSwitchUpdatesCurrentImmediatelyWithoutRelaunch() {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: FlowrrLanguage.preferenceKey)
        defer {
            if let original {
                defaults.set(original, forKey: FlowrrLanguage.preferenceKey)
            } else {
                defaults.removeObject(forKey: FlowrrLanguage.preferenceKey)
            }
            AppLocalization.updateNativeLanguage(FlowrrLanguage.configured(in: defaults), defaults: defaults)
        }

        AppLocalization.apply(.english, defaults: defaults)
        XCTAssertEqual(FlowrrLanguage.current, .english)

        AppLocalization.apply(.simplifiedChinese, defaults: defaults)
        XCTAssertEqual(FlowrrLanguage.current, .simplifiedChinese)

        AppLocalization.apply(.traditionalChinese, defaults: defaults)
        XCTAssertEqual(FlowrrLanguage.current, .traditionalChinese)
    }

    func testCatalogsContainTheSameKeysAndLocalizedWorkspaceTerms() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Flowrr/Resources")
        func load(_ tag: String) throws -> [String: String] {
            let url = resources.appendingPathComponent("\(tag).lproj/Localizable.strings")
            let data = try Data(contentsOf: url)
            let catalog = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            return try XCTUnwrap(catalog as? [String: String])
        }
        let english = try load("en")
        let simplified = try load("zh-Hans")
        let traditional = try load("zh-Hant")
        XCTAssertEqual(Set(english.keys), Set(simplified.keys))
        XCTAssertEqual(Set(english.keys), Set(traditional.keys))
        for catalog in [english, simplified, traditional] {
            XCTAssertTrue(catalog.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            for key in ["palette.keyboardHelp", "粘贴 Mermaid",
                        "空白画布", "外观形状", "混合", "放置节点", "上一页", "下一页", "退出预览",
                        "文档标题", "status.counts", "status.selection", "status.panning",
                        "status.placing", "status.source", "status.target",
                        "theme.paper", "nodeColor.slate", "mermaid.diagnostic",
                        "重新打开 Flowrr 后应用语言设置。", "Expected ‘flowchart TD’ or ‘flowchart LR’."] {
                XCTAssertNotNil(catalog[key], "Missing \(key)")
            }
        }
        XCTAssertEqual(english["画板工具"], "Drawing Tools")
        XCTAssertEqual(simplified["导出"], "导出")
        XCTAssertEqual(traditional["导出"], "匯出")
        XCTAssertEqual(simplified["theme.paper"], "纸张")
        XCTAssertEqual(traditional["theme.paper"], "紙張")
        XCTAssertEqual(english["import.summary"], "%1$@: %2$ld nodes, %3$ld connectors, %4$ld groups")
    }
}
