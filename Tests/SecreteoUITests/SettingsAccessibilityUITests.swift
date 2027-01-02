import XCTest

@MainActor
final class SettingsAccessibilityUITests: SecreteoUITestCase {
    private func requireForeground(_ app: XCUIApplication) throws {
        guard app.state == .runningForeground else { throw XCTSkip("The app is not in front") }
    }

    private func announcedLabel(of element: XCUIElement) -> String {
        element.label.isEmpty ? element.title : element.label
    }

    func testSettingsLightModeAccessibilityLabelsAndNavigation() throws {
        let profiles = #"[{\"bundleIdentifier\":\"com.apple.TextEdit\",\"mode\":\"clean\",\"preservesCodeTokens\":true}]"#
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"clean","dictationAutoStop":true,"dictationPolishEngine":"ollama","dictationApplicationTextProfiles":"\#(profiles)""#,
            arguments: [
                "-AppleInterfaceStyle", "Light", "-NSRequiresAquaSystemAppearance", "YES",
                "-seed-ollama-models", "-seed-model-shelf"
            ])
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        // Dictation tab: selected state, labeled pickers, and Escape to cancel hotkey recording.
        XCTAssertTrue(app.control(withIdentifier: "settings-tab-dictation").isSelected)
        XCTAssertFalse(app.control(withIdentifier: "settings-tab-text").isSelected)
        let microphoneCheck = app.control(withIdentifier: "settings-dictation-check-microphone")
        XCTAssertTrue(microphoneCheck.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(microphoneCheck.value as? String, "Allowed")
        let practiceCheck = app.control(withIdentifier: "settings-dictation-check-practice")
        XCTAssertTrue(practiceCheck.waitForExistenceFast(timeout: 5))
        XCTAssertNotEqual(practiceCheck.value as? String, "Allowed", "Only a permission is allowed")

        let recorder = app.control(withIdentifier: "settings-dictation-hotkey-recorder")
        XCTAssertTrue(recorder.waitForStableFrame(timeout: 5))
        XCTAssertEqual(recorder.label, "Dictation Shortcut")
        XCTAssertTrue(renderedText(of: recorder).contains("⌃⌥⌘D"))
        try requireForeground(app)
        recorder.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: recorder).contains("Press keys…") })
        try requireForeground(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: recorder).contains("⌃⌥⌘D") })

        for (identifier, expectedLabel) in [
            ("settings-dictation-modifier-key", "Hold a Key to Dictate"),
            ("settings-dictation-modifier-double-tap", "Double-Tap for Hands-Free Dictation"),
            ("settings-dictation-hold-space-mute", "Hold Space to Mute"),
            ("settings-dictation-auto-stop-pause", "Pause Length"),
            ("settings-dictation-language", "Language"),
            ("settings-dictation-microphone-device", "Microphone")
        ] {
            let control = app.control(withIdentifier: identifier)
            XCTAssertTrue(app.revealInSettings(control), identifier)
            XCTAssertEqual(announcedLabel(of: control), expectedLabel, identifier)
        }
        let mouse = app.control(withIdentifier: "settings-dictation-mouse-recorder")
        XCTAssertEqual(mouse.label, "Push-to-Talk Mouse Button")
        XCTAssertEqual(mouse.value as? String, "Off")
        let capsule = app.control(withIdentifier: "settings-dictation-indicator-capsule")
        XCTAssertTrue(app.revealInSettings(capsule))
        XCTAssertTrue(capsule.isSelected)
        let panelSurface = app.control(withIdentifier: "settings-dictation-panel-surface")
        XCTAssertTrue(app.revealInSettings(panelSurface))
        XCTAssertEqual(panelSurface.label, "Capsule Appearance, Glass")
        XCTAssertFalse(
            app.staticTexts["Capsule Appearance"].exists,
            "Row title must stay hidden from accessibility when SettingsSegments announces it")
        attachScreenshot(named: "pr-settings-light-dictation")

        // Text tab: profiles, code toggle, vocabulary add/remove, dictionary backup labels.
        app.openSettingsTab(.text)
        XCTAssertTrue(app.control(withIdentifier: "settings-tab-text").isSelected)
        let textMode = app.control(withIdentifier: "settings-dictation-text-mode")
        XCTAssertTrue(textMode.waitForStableFrame(timeout: 5))
        XCTAssertEqual(announcedLabel(of: textMode), "Text Mode", textMode.debugDescription)
        XCTAssertEqual(textMode.value as? String, "Clean")
        XCTAssertEqual(app.buttons["settings-dictation-dictionary-export"].label, "Export Dictionary…")
        XCTAssertEqual(app.buttons["settings-dictation-dictionary-import"].label, "Import Dictionary…")

        let syncSwitch = app.control(withIdentifier: "settings-dictation-dictionary-sync-portavoz")
        XCTAssertTrue(app.revealInSettings(syncSwitch))
        let isOn = { syncSwitch.value as? Int == 1 || syncSwitch.value as? String == "1" }
        XCTAssertFalse(isOn())
        syncSwitch.click()
        let consentSheet = app.control(withIdentifier: "settings-dictation-dictionary-sync-consent")
        XCTAssertTrue(consentSheet.waitForExistenceFast(timeout: 5))
        app.buttons["settings-dictation-dictionary-sync-cancel"].click()
        XCTAssertTrue(consentSheet.waitForDisappearance(timeout: 5))
        XCTAssertFalse(isOn())
        syncSwitch.click()
        XCTAssertTrue(consentSheet.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(
            renderedText(of: app.control(withIdentifier: "settings-dictation-dictionary-sync-retention")),
            "Deleted terms and replacement triggers stay in that file for at least 90 days.")
        attachScreenshot(named: "pr-settings-light-sync-consent")
        app.buttons["settings-dictation-dictionary-sync-confirm"].click()
        XCTAssertTrue(consentSheet.waitForDisappearance(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { isOn() })

        let disclosure = app.buttons["settings-dictation-profiles"]
        XCTAssertTrue(app.revealInSettings(disclosure))
        XCTAssertEqual(disclosure.value as? String, "Collapsed")
        disclosure.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { disclosure.value as? String == "Expanded" })

        let profileMode = app.control(withIdentifier: "settings-dictation-profile-mode-com.apple.TextEdit")
        XCTAssertTrue(profileMode.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(announcedLabel(of: profileMode).contains("Text Mode"), profileMode.debugDescription)
        let profileTranslate = app.control(withIdentifier: "settings-dictation-profile-translate-com.apple.TextEdit")
        XCTAssertEqual(profileTranslate.value as? String, "Default")
        let codeToggle = app.buttons["settings-dictation-profile-code-com.apple.TextEdit"]
        XCTAssertEqual(codeToggle.value as? String, "On")
        codeToggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { codeToggle.value as? String == "Off" })
        let profileInsert = app.control(withIdentifier: "settings-dictation-profile-insert-com.apple.TextEdit")
        XCTAssertTrue(announcedLabel(of: profileInsert).contains("Insert by"), profileInsert.debugDescription)
        XCTAssertEqual(profileInsert.value as? String, "Paste")
        let profileReturn = app.buttons["settings-dictation-profile-return-com.apple.TextEdit"]
        XCTAssertTrue(announcedLabel(of: profileReturn).contains("Press Return"), profileReturn.debugDescription)
        XCTAssertEqual(profileReturn.value as? String, "Off")
        profileReturn.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { profileReturn.value as? String == "On" })

        let vocabField = app.textFields["settings-dictation-vocabulary-field"]
        XCTAssertTrue(app.revealInSettings(vocabField))
        try requireForeground(app)
        vocabField.click()
        vocabField.typeText("Kubernetes\r")
        let removeVocab = app.buttons["settings-dictation-vocabulary-remove"]
        XCTAssertTrue(removeVocab.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(removeVocab.label, "Remove “Kubernetes”")
        attachScreenshot(named: "pr-settings-light-text")
        removeVocab.click()
        XCTAssertTrue(removeVocab.waitForDisappearance(timeout: 5))

        // Polish tab: recipe action labels and Tab-out of TextEditor + Escape dismissal.
        app.openSettingsTab(.polish)
        let ollamaModel = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(ollamaModel.waitForStableFrame(timeout: 5))
        XCTAssertEqual(announcedLabel(of: ollamaModel), "Ollama Model")
        let duplicateBullets = app.buttons["settings-dictation-recipe-duplicate-builtin.bullets"]
        XCTAssertTrue(app.revealInSettings(duplicateBullets))
        XCTAssertTrue(duplicateBullets.label.contains("Bullet list"))
        attachScreenshot(named: "pr-settings-light-polish")

        app.buttons["settings-dictation-recipe-new"].click()
        let nameField = app.textFields["dictation-recipe-name"]
        let instructionView = app.textViews["dictation-recipe-instruction"]
        XCTAssertTrue(nameField.waitForHittable(timeout: 5))
        try requireForeground(app)
        nameField.click()
        nameField.typeText("Brief")
        instructionView.click()
        instructionView.typeText("Keep it concise.")
        try requireForeground(app)
        app.typeKey(.tab, modifierFlags: [])
        XCTAssertFalse((instructionView.value as? String ?? "").contains("\t"), "Tab must leave TextEditor")
        let focusTargets = [nameField, app.buttons["dictation-recipe-save"]]
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) {
                focusTargets.contains { $0.value(forKey: "hasKeyboardFocus") as? Bool == true }
            }, "Tab moves focus to a field that can take it")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(nameField.waitForDisappearance(timeout: 5))

        // History & General tabs: retention label and model removal button label.
        app.openSettingsTab(.history)
        let historyToggle = app.control(withIdentifier: "settings-dictation-history")
        XCTAssertTrue(historyToggle.waitForStableFrame(timeout: 5))
        historyToggle.click()
        let retention = app.control(withIdentifier: "settings-dictation-history-retention")
        XCTAssertTrue(retention.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(announcedLabel(of: retention), "Keep Dictations For")

        app.openSettingsTab(.general)
        let firstModel = app.control(withIdentifier: "settings-model-0")
        XCTAssertTrue(app.revealInSettings(firstModel))
        attachScreenshot(named: "pr-settings-light-general")

        app.openSettingsTab(.dictation)
        let enabledToggle = app.control(withIdentifier: "settings-dictation-enabled")
        XCTAssertTrue(enabledToggle.waitForStableFrame(timeout: 5))
        enabledToggle.click()

        app.openSettingsTab(.general)
        let removeModel = app.buttons["settings-model-remove-0"]
        XCTAssertTrue(app.revealInSettings(removeModel))
        XCTAssertEqual(removeModel.label, "Remove Sample Voice Detector")
    }

    func testADamagedSharedDictionaryIsReportedAndCanBeReset() throws {
        let app = try XCUIApplication.launchSettings(
            #""sharedDictionaryPortavozEnabled":true"#,
            arguments: ["-seed-dictation-corrupt-shared-dictionary"])
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        app.openSettingsTab(.text)
        let status = app.control(withIdentifier: "settings-dictation-dictionary-sync-status")
        XCTAssertTrue(app.revealInSettings(status))
        XCTAssertEqual(
            renderedText(of: status),
            "The shared dictionary file could not be read and was left unchanged.")

        let reset = app.buttons["settings-dictation-dictionary-sync-reset"]
        XCTAssertTrue(app.revealInSettings(reset))
        attachScreenshot(named: "pr-settings-shared-dictionary-damaged")
        reset.click()
        let confirm = app.buttons["settings-dictation-dictionary-sync-reset-confirm"]
        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5))
        attachScreenshot(named: "pr-settings-shared-dictionary-reset-confirm")
        try requireForeground(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(confirm.waitForDisappearance(timeout: 5))
        XCTAssertTrue(reset.exists, "Cancelling changes nothing")

        reset.click()
        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5))
        confirm.click()
        XCTAssertTrue(reset.waitForDisappearance(timeout: 5))
        XCTAssertFalse(status.exists, "Sharing works again")
    }

    func testSharedTermsThatDoNotFitAreCounted() throws {
        let app = try XCUIApplication.launchSettings(
            #""sharedDictionaryPortavozEnabled":true"#,
            arguments: ["-seed-dictation-oversized-shared-dictionary"])
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        app.openSettingsTab(.text)
        let status = app.control(withIdentifier: "settings-dictation-dictionary-sync-status")
        // A hundred rows are taller than the usual search.
        app.control(withIdentifier: "settings-root").scroll(byDeltaX: 0, deltaY: -2_400)
        XCTAssertTrue(app.revealInSettings(status))
        XCTAssertEqual(renderedText(of: status), "Shared terms not in use: 20.")
        attachScreenshot(named: "pr-settings-shared-dictionary-unused-terms")
    }

    func testHistoryLightModeEscapeAndAccessibility() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += [
            "-AppleInterfaceStyle", "Light", "-NSRequiresAquaSystemAppearance", "YES",
            "-seed-dictation-history", "-seed-dictation-history-records"
        ]
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        let historyButton = app.buttons["menu-bar-history"]
        XCTAssertTrue(historyButton.waitForStableFrame(timeout: 30))
        historyButton.click()
        XCTAssertTrue(app.control(withIdentifier: "dictation-history").waitForExistenceFast(timeout: 5))

        let search = app.textFields["dictation-history-search"]
        XCTAssertTrue(search.waitForStableFrame(timeout: 5))
        XCTAssertEqual(search.label, "Search Dictations")
        try requireForeground(app)
        search.click()
        search.typeText("notes")
        let clear = app.buttons["dictation-history-search-clear"]
        XCTAssertTrue(clear.waitForExistenceFast(timeout: 5))
        try requireForeground(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(clear.waitForDisappearance(timeout: 5), "Escape clears a non-empty search query")
        XCTAssertTrue(app.control(withIdentifier: "dictation-history").exists)

        let originalToggle = app.buttons["dictation-history-original-0"]
        XCTAssertTrue(originalToggle.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(originalToggle.label, "Original")
        XCTAssertEqual(originalToggle.value as? String, "Collapsed")
        let appFilter = app.control(withIdentifier: "dictation-history-app-filter")
        XCTAssertEqual(announcedLabel(of: appFilter), "App")
        XCTAssertEqual(appFilter.value as? String, "All Apps")

        let teachButton = app.buttons["dictation-history-teach-0"]
        teachButton.click()
        let teachHeard = app.textFields["dictation-history-teach-heard"]
        XCTAssertTrue(teachHeard.waitForStableFrame(timeout: 5))
        try requireForeground(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(teachHeard.waitForDisappearance(timeout: 5), "Escape dismisses Teach Replacement popover")
    }

    func testOnboardingLightModeKeyboardAndAccessibility() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += [
            "-show-onboarding", "-AppleInterfaceStyle", "Light", "-NSRequiresAquaSystemAppearance", "YES",
            "-seed-dictation", "-seed-dictation-delivery", "-seed-dictation-verified"
        ]
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        let micAllowed = app.control(withIdentifier: "onboarding-microphone-allowed")
        XCTAssertTrue(micAllowed.waitForExistence(timeout: 30))
        XCTAssertEqual(micAllowed.label, "Microphone Allowed")
        XCTAssertEqual(app.control(withIdentifier: "onboarding-accessibility-allowed").label, "Accessibility Allowed")
        attachScreenshot(named: "pr-onboarding-light")

        try requireForeground(app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.control(withIdentifier: "onboarding-model").waitForExistenceFast(timeout: 5))
        try requireForeground(app)
        app.typeKey(.return, modifierFlags: [])
        let field = app.control(withIdentifier: "onboarding-dictation-practice-field")
        XCTAssertTrue(field.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.buttons["onboarding-skip"].isHittable)
    }
}
