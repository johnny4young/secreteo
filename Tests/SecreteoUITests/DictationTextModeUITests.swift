import AppKit
import XCTest

final class DictationTextModeUITests: SecreteoUITestCase {
    @MainActor
    func testApplicationProfileUsesNativePickerAndKeepsTheOriginal() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments.append("-seed-dictation-profile-picker")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("secreteo-profiles-\(UUID().uuidString)", isDirectory: true)
        app.launchEnvironment["TMPDIR"] = root.path
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationTextMode":"literal","dictationApplicationTextProfiles":"[]"}"#
        let original = try makeApplication(in: app)
        let originalBytes = try Data(contentsOf: original)
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        try openSettings(app)
        let global = app.control(withIdentifier: "settings-dictation-text-mode")
        XCTAssertTrue(app.revealInSettings(global))
        try select(.clean, prefix: "settings-dictation-text-mode", in: app)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: global).contains(cleanTitle) })
        try openProfiles(in: app)
        let add = app.buttons["settings-dictation-profile-add"]
        XCTAssertTrue(app.revealInSettings(add))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-profile-presets").exists)
        XCTAssertFalse(app.staticTexts["settings-dictation-profile-error"].exists)
        add.click()
        let picker = app.sheets.firstMatch
        guard picker.waitForExistenceFast(timeout: 5) else {
            XCTFail("The real application chooser must appear")
            return
        }
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { picker.buttons["OKButton"].isEnabled })
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(picker.waitForDisappearance(timeout: 5))
        let prefix = "settings-dictation-profile-mode-com.johnny4young.secreteo.profile.fixture"
        let profile = app.control(withIdentifier: prefix)
        XCTAssertTrue(profile.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: profile).contains(cleanTitle), "A new profile starts with the chosen global mode")
        for rowPrefix in [
            "settings-dictation-profile-language-",
            "settings-dictation-profile-mode-",
            "settings-dictation-profile-translate-",
            "settings-dictation-profile-insert-",
            "settings-dictation-profile-return-"
        ] {
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", rowPrefix))
            XCTAssertEqual(rows.count, 1, "One profile, one row of each control")
        }
        attachScreenshot(named: "pr-settings-application-profile")
        let language = app.control(
            withIdentifier: "settings-dictation-profile-language-com.johnny4young.secreteo.profile.fixture")
        XCTAssertTrue(renderedText(of: language).contains(defaultTitle), "A new profile follows the default language")
        language.click()
        let spanish = app.menuItems["settings-dictation-profile-language-com.johnny4young.secreteo.profile.fixture-es"]
        XCTAssertTrue(spanish.waitForExistenceFast(timeout: 5))
        spanish.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: language).contains(spanishTitle) })
        try select(.literal, prefix: prefix, in: app)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: profile).contains("Literal") })
        let translation = app.control(
            withIdentifier: "settings-dictation-profile-translate-com.johnny4young.secreteo.profile.fixture")
        XCTAssertTrue(
            renderedText(of: translation).contains(defaultTitle),
            "A new profile follows the default translation")
        let codeToggle = app.buttons["settings-dictation-profile-code-com.johnny4young.secreteo.profile.fixture"]
        XCTAssertTrue(codeToggle.exists)
        codeToggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: codeToggle).contains(UITestLocale.environmentLocale == "es" ? "Activado" : "On")
        })
        let insertPicker = app.control(
            withIdentifier: "settings-dictation-profile-insert-com.johnny4young.secreteo.profile.fixture")
        let pasteTitle = UITestLocale.environmentLocale == "es" ? "Pegar" : "Paste"
        let typeTitle = UITestLocale.environmentLocale == "es" ? "Escribir" : "Type"
        XCTAssertTrue(renderedText(of: insertPicker).contains(pasteTitle))
        insertPicker.click()
        let typeOption = app.menuItems["settings-dictation-profile-insert-com.johnny4young.secreteo.profile.fixture-type"]
        XCTAssertTrue(typeOption.waitForExistenceFast(timeout: 5))
        typeOption.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: insertPicker).contains(typeTitle) })
        let returnToggle = app.buttons["settings-dictation-profile-return-com.johnny4young.secreteo.profile.fixture"]
        XCTAssertTrue(returnToggle.isEnabled)
        XCTAssertTrue(renderedText(of: returnToggle).contains(UITestLocale.environmentLocale == "es" ? "Apagado" : "Off"))
        returnToggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: returnToggle).contains(UITestLocale.environmentLocale == "es" ? "Activado" : "On")
        })
        XCTAssertTrue(renderedText(of: global).contains(cleanTitle), "An application override must not rewrite the default")
        let remove = app.buttons["settings-dictation-profile-remove-com.johnny4young.secreteo.profile.fixture"]
        XCTAssertTrue(app.revealInSettings(remove))
        XCTAssertTrue(remove.label.hasSuffix(": Fixture"), "The row names the app, not its bundle identifier: \(remove.label)")
        remove.click()
        XCTAssertTrue(profile.waitForDisappearance(timeout: 5))
        let presets = app.control(withIdentifier: "settings-dictation-profile-presets")
        presets.click()
        for presetID in ["settings-dictation-profile-preset-chat", "settings-dictation-profile-preset-email",
                         "settings-dictation-profile-preset-code"] {
            XCTAssertTrue(app.menuItems[presetID].waitForExistence(timeout: 5), "Missing preset \(presetID)")
        }
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
    }

    @MainActor
    func testCorruptProfilesShowAnExplicitResetWithoutChangingTheDefault() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"literal","dictationApplicationTextProfiles":"not json""#)
        defer { finishUITestApplication(app) }
        app.openSettingsTab(.text)
        try openProfiles(in: app)
        let warning = app.staticTexts["settings-dictation-profiles-invalid"]
        XCTAssertTrue(warning.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["settings-dictation-profile-add"].exists)
        let reset = app.buttons["settings-dictation-profile-reset"]
        XCTAssertTrue(app.revealInSettings(reset))
        reset.click()
        XCTAssertTrue(warning.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.buttons["settings-dictation-profile-add"].waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(of: app.control(withIdentifier: "settings-dictation-text-mode")).contains("Literal"))
        let disclosure = app.buttons["settings-dictation-profiles"]
        XCTAssertTrue(app.revealInSettings(disclosure))
        disclosure.click()
        XCTAssertTrue(app.buttons["settings-dictation-profile-add"].waitForDisappearance(timeout: 5))
        XCTAssertTrue(renderedText(of: disclosure).contains(
            UITestLocale.environmentLocale == "es" ? "Contraído" : "Collapsed"))
    }

    @MainActor
    func testSessionModeOverrideCancelsAndRestartsWithoutChangingDefaults() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments.append("-seed-dictation")
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationTextMode":"literal"}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        let dictate = app.buttons["menu-bar-dictate"]
        XCTAssertTrue(dictate.waitForHittable(timeout: 5))
        dictate.click()
        let mode = app.control(withIdentifier: "dictation-panel-text-mode")
        XCTAssertTrue(mode.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.staticTexts["dictation-panel-language"].exists)
        XCTAssertFalse(app.staticTexts["dictation-panel-mode-override"].exists)
        XCTAssertTrue(renderedText(of: mode).contains("Literal"))
        try select(.clean, prefix: "dictation-panel-text-mode", in: app)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: mode).contains(cleanTitle) })
        app.buttons["dictation-panel-cancel"].click()
        XCTAssertTrue(mode.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.prepareForInteraction())
        dictate.click()
        XCTAssertTrue(mode.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: mode).contains("Literal"), "A cancelled session must not retain its override")
        app.buttons["dictation-panel-cancel"].click()
        XCTAssertTrue(mode.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testApplicationProfileLanguageOverrideShowsBadgeInCapsule() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments.append("-seed-dictation")
        let profiles =
            #"[{\"bundleIdentifier\":\"com.johnny4young.secreteo.fixture.receiver\",\"mode\":\"clean\",\"language\":\"es\"}]"#
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationLanguage":"en","dictationApplicationTextProfiles":"\#(profiles)"}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        let dictate = app.buttons["menu-bar-dictate"]
        XCTAssertTrue(dictate.waitForHittable(timeout: 5))
        dictate.click()
        let badge = app.staticTexts["dictation-panel-language"]
        XCTAssertTrue(badge.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: badge).contains(spanishTitle))
        XCTAssertTrue(app.dialogs["dictation-panel"].frame.contains(badge.frame))
        attachScreenshot(named: "pr-capsule-language-override")
        app.buttons["dictation-panel-cancel"].click()
        XCTAssertTrue(badge.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testAutomaticProfileLanguageOverrideShowsAutoBadgeUnderAppleSpeech() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments.append("-seed-dictation")
        let profiles =
            #"[{\"bundleIdentifier\":\"com.johnny4young.secreteo.fixture.receiver\",\"mode\":\"clean\",\"language\":\"auto\"}]"#
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"en","dictationApplicationTextProfiles":"\#(profiles)"}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        let dictate = app.buttons["menu-bar-dictate"]
        XCTAssertTrue(dictate.waitForHittable(timeout: 5))
        dictate.click()
        let badge = app.staticTexts["dictation-panel-language"]
        XCTAssertTrue(badge.waitForExistenceFast(timeout: 5))
        let automatic = UITestLocale.environmentLocale == "es" ? "Automático" : "Automatic"
        XCTAssertTrue(renderedText(of: badge).contains(automatic))
        XCTAssertFalse(renderedText(of: badge).contains("EN"))
        app.buttons["dictation-panel-cancel"].click()
        XCTAssertTrue(badge.waitForDisappearance(timeout: 5))
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) throws {
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        app.buttons["menu-settings"].click()
        XCTAssertTrue(app.control(withIdentifier: "settings-root").waitForExistence(timeout: 5))
        app.openSettingsTab(.text)
    }

    @MainActor
    private func openProfiles(in app: XCUIApplication) throws {
        let disclosure = app.control(withIdentifier: "settings-dictation-profiles")
        XCTAssertTrue(app.revealInSettings(disclosure))
        disclosure.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: disclosure).contains(UITestLocale.environmentLocale == "es" ? "Expandido" : "Expanded")
        })
    }

    private enum Mode: String { case literal, clean }

    @MainActor
    private func select(_ mode: Mode, prefix: String, in app: XCUIApplication) throws {
        let picker = app.control(withIdentifier: prefix)
        if prefix.hasPrefix("settings-") { XCTAssertTrue(app.revealInSettings(picker)) }
        XCTAssertTrue(picker.waitForHittable(timeout: 5))
        picker.click()
        let option = app.menuItems[prefix + "-" + mode.rawValue]
        XCTAssertTrue(option.waitForExistenceFast(timeout: 5))
        option.click()
    }

    private var cleanTitle: String { UITestLocale.environmentLocale == "es" ? "Limpio" : "Clean" }
    private var defaultTitle: String { UITestLocale.environmentLocale == "es" ? "Predeterminado" : "Default" }
    private var spanishTitle: String { UITestLocale.environmentLocale == "es" ? "Español" : "Spanish" }

    @MainActor
    private func makeApplication(in app: XCUIApplication) throws -> URL {
        let root = URL(fileURLWithPath: try XCTUnwrap(app.launchEnvironment["TMPDIR"]), isDirectory: true)
        let directory = root.appendingPathComponent("dictation-profile-applications/Fixture.app/Contents")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plist = directory.appendingPathComponent("Info.plist")
        let values = ["CFBundleIdentifier": "com.johnny4young.secreteo.profile.fixture", "CFBundlePackageType": "APPL",
                      "CFBundleName": "Fixture", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: plist)
        return plist
    }

    @MainActor
    func testBrowserDomainProfileNormalizesUrlSeedsPresetAndRemovesCleanly() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"literal","dictationApplicationTextProfiles":"[]""#)
        defer { finishUITestApplication(app) }
        app.openSettingsTab(.text)
        try openProfiles(in: app)

        let addWebsite = app.buttons["settings-dictation-profile-domain-new"]
        XCTAssertTrue(app.revealInSettings(addWebsite))
        addWebsite.click()

        let browserPicker = app.control(withIdentifier: "settings-dictation-profile-domain-browser")
        let domainField = app.textFields["settings-dictation-profile-domain-field"]
        let submit = app.buttons["settings-dictation-profile-domain-add"]
        XCTAssertTrue(domainField.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.revealInSettings(domainField))
        XCTAssertTrue(browserPicker.exists)
        XCTAssertFalse(submit.isEnabled)

        domainField.click()
        app.typeText("https://www.GitHub.com/org/repo\r")

        let modeRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier ENDSWITH %@", "#github.com"))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { modeRows.count >= 1 })
        let codeButton = app.descendants(matching: .button)
            .matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                "settings-dictation-profile-code-", "#github.com"))
            .firstMatch
        XCTAssertTrue(codeButton.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: codeButton).contains(UITestLocale.environmentLocale == "es" ? "Activado" : "On"))

        let removeButton = app.descendants(matching: .button)
            .matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                "settings-dictation-profile-remove-", "#github.com"))
            .firstMatch
        XCTAssertTrue(app.revealInSettings(removeButton))
        removeButton.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !removeButton.exists })
    }

    @MainActor
    func testUncuratedBrowserWithSavedWebsiteRuleAppearsInPickerAndManagesDomains() throws {
        let seededRules = #"[{"bundleIdentifier":"com.example.CustomBrowser","domain":"example.com","mode":"clean"}]"#
        let escapedRules = seededRules.replacingOccurrences(of: #"""#, with: #"\""#)
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"literal","dictationApplicationTextProfiles":"[]","dictationWebsiteTextProfiles":"\#(escapedRules)""#)
        defer { finishUITestApplication(app) }
        app.openSettingsTab(.text)
        try openProfiles(in: app)

        let existingRemove = app.buttons["settings-dictation-profile-remove-com.example.CustomBrowser#example.com"]
        XCTAssertTrue(existingRemove.waitForExistenceFast(timeout: 5))

        let addWebsite = app.buttons["settings-dictation-profile-domain-new"]
        XCTAssertTrue(app.revealInSettings(addWebsite))
        addWebsite.click()

        let browserPicker = app.control(withIdentifier: "settings-dictation-profile-domain-browser")
        let domainField = app.textFields["settings-dictation-profile-domain-field"]
        XCTAssertTrue(domainField.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.revealInSettings(browserPicker))
        browserPicker.click()

        let customItem = app.menuItems["com.example.CustomBrowser"]
        XCTAssertTrue(customItem.waitForExistenceFast(timeout: 5))
        customItem.click()

        domainField.click()
        app.typeText("github.com\r")

        let codeButton = app.buttons["settings-dictation-profile-code-com.example.CustomBrowser#github.com"]
        XCTAssertTrue(codeButton.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: codeButton).contains(UITestLocale.environmentLocale == "es" ? "Activado" : "On"))

        for id in [
            "settings-dictation-profile-remove-com.example.CustomBrowser#github.com",
            "settings-dictation-profile-remove-com.example.CustomBrowser#example.com"
        ] {
            let remove = app.buttons[id]
            XCTAssertTrue(app.revealInSettings(remove))
            remove.click()
            XCTAssertTrue(waitForUITestCondition(timeout: 5) { !remove.exists })
        }
    }

    @MainActor
    func testTerminalProfileDisablesPressReturnToggle() throws {
        let profiles = #"[{"bundleIdentifier":"com.apple.Terminal","mode":"clean","insertMethod":"type","pressReturnAfterInsert":true}]"#
        let escaped = profiles.replacingOccurrences(of: #"""#, with: #"\""#)
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"literal","dictationApplicationTextProfiles":"\#(escaped)""#)
        defer { finishUITestApplication(app) }
        app.openSettingsTab(.text)
        try openProfiles(in: app)

        let returnToggle = app.buttons["settings-dictation-profile-return-com.apple.Terminal"]
        XCTAssertTrue(returnToggle.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(returnToggle.isEnabled)
        XCTAssertEqual(returnToggle.value as? String, UITestLocale.environmentLocale == "es" ? "Apagado" : "Off")
    }

    @MainActor
    func testSeededModeOverrideShowsBadgeInCapsule() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += ["-seed-dictation", "-seed-dictation-mode-override-polish"]
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationTextMode":"clean"}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        let dictate = app.buttons["menu-bar-dictate"]
        XCTAssertTrue(dictate.waitForHittable(timeout: 5))
        dictate.click()
        let badge = app.staticTexts["dictation-panel-mode-override"]
        XCTAssertTrue(badge.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.dialogs["dictation-panel"].frame.contains(badge.frame))
        attachScreenshot(named: "pr-capsule-mode-override")
        app.buttons["dictation-panel-cancel"].click()
        XCTAssertTrue(badge.waitForDisappearance(timeout: 5))
    }
}
