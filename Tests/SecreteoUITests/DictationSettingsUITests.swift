import XCTest

@MainActor
final class DictationSettingsUITests: SecreteoUITestCase {
    private func launch(_ arguments: String...) throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += arguments
        app.launchSecreteo()
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        app.buttons["menu-settings"].click()
        XCTAssertTrue(app.control(withIdentifier: "settings-root").waitForExistence(timeout: 5))
        return app
    }

    private func launchEnabled(
        defaults: String = "", arguments: [String] = [], language: String = "en"
    ) throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true, language: language)
        app.launchArguments += arguments
        let extra = defaults.isEmpty ? "" : ",\(defaults)"
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = "{\"globalDictationEnabled\":true\(extra)}"
        app.launchSecreteo()
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        app.buttons["menu-settings"].click()
        XCTAssertTrue(app.control(withIdentifier: "settings-root").waitForExistence(timeout: 5))
        return app
    }

    private func importCheckBox(in app: XCUIApplication, identifier: String, matching text: String) -> XCUIElement {
        let boxes = app.checkBoxes.matching(identifier: identifier).allElementsBoundByIndex
        return boxes.first { $0.label == text || $0.title == text } ?? app.checkBoxes[text]
    }

    /// Synthesized input is global, so it must never reach another app.
    private func requireForeground(_ app: XCUIApplication) throws {
        guard app.state == .runningForeground else { throw XCTSkip("The app is not in front") }
    }

    private func assertControlsExist(
        _ identifiers: [String], in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        // One tree read covers settled controls; missing ones retain their individual wait.
        var nodes = (try? app.snapshot().children) ?? []
        var present = Set<String>()
        while let node = nodes.popLast() {
            present.insert(node.identifier)
            nodes.append(contentsOf: node.children)
        }
        for identifier in identifiers {
            XCTAssertTrue(
                present.contains(identifier) || app.control(withIdentifier: identifier).waitForExistence(timeout: 5),
                identifier, file: file, line: line)
        }
    }

    func testTurningDictationOnMakesThisAppTheOwner() throws {
        let app = try launch()
        defer { finishUITestApplication(app) }
        let recorder = app.control(withIdentifier: "settings-dictation-hotkey-recorder")
        XCTAssertTrue(recorder.exists)
        XCTAssertTrue(renderedText(of: recorder).contains("⌃⌥⌘D"))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-shortcut-default").exists, "Only a changed one")
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-shortcut-recovered").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-shortcut-retry").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-sounds").exists, "Off, only the toggle shows")
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-panel-surface").exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-model-download").exists)
        let setUp = app.buttons["menu-bar-set-up-dictation"]
        XCTAssertTrue(setUp.exists, "Off, the menu offers setup, not a dead Dictate")
        XCTAssertTrue(renderedText(of: setUp).contains("Turn On Dictation"), "The button names the missing step")
        XCTAssertFalse(app.buttons["menu-bar-dictate"].exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-failed-to-start").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-tab-text").exists, "Off, there is no text to shape")
        XCTAssertFalse(app.control(withIdentifier: "settings-tab-polish").exists)
        assertControlsExist(["settings-tab-dictation", "settings-tab-history", "settings-tab-general"], in: app)
        attachScreenshot(named: "pr-settings-dictation")

        app.control(withIdentifier: "settings-dictation-enabled").click()

        let enabled = app.control(withIdentifier: "settings-dictation-enabled")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { enabled.value as? Int == 1 || enabled.value as? String == "1" })
        XCTAssertTrue(app.buttons["menu-bar-dictate"].waitForExistence(timeout: 5), "Only the owner offers Dictate")
        XCTAssertFalse(app.buttons["menu-bar-set-up-dictation"].exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-handoff-failed").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-take-ownership").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-shortcut-unavailable").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-model-progress").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-model-failed").exists)

        assertControlsExist(SettingsTabIdentifier.allCases.map(\.rawValue), in: app)
        assertControlsExist([
            "settings-dictation-practice-field", "settings-dictation-practice-start",
            "settings-dictation-paste-last-hotkey",
            "settings-dictation-mouse-recorder", "settings-dictation-modifier-key",
            "settings-dictation-modifier-double-tap", "settings-dictation-sounds",
            "settings-dictation-compact", "settings-dictation-indicator-capsule", "settings-dictation-speech-gate",
            "settings-dictation-compact-elapsed", "settings-dictation-compact-backdrop",
            "settings-dictation-panel-surface", "settings-dictation-panel-surface-glass",
            "settings-dictation-panel-surface-solid",
            "settings-dictation-hold-space-mute", "settings-dictation-auto-stop", "settings-dictation-engine",
            "settings-dictation-language",
            "settings-dictation-microphone-device"
        ], in: app)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-paste-last-taken").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-mouse-clear").exists, "No button is set")
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-hold-space-mute-unavailable").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-auto-stop-pause").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-modifier-unavailable").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-modifier-double-tap-conflict").exists)
        XCTAssertTrue(
            app.control(withIdentifier: "settings-dictation-modifier-fn-note").exists, "Fn is held by default")
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-modifier-fn-settings").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-practice-missing").exists)
        attachScreenshot(named: "pr-settings-tab-dictation")

        try requireForeground(app)
        app.control(withIdentifier: "settings-root").scroll(byDeltaX: 0, deltaY: -1_200)
        attachScreenshot(named: "pr-settings-tab-dictation-bottom")

        app.openSettingsTab(.text)
        assertControlsExist([
            "settings-dictation-text-mode", "settings-dictation-filler", "settings-dictation-dict-trigger",
            "settings-dictation-dict-replacement", "settings-dictation-dict-add", "settings-dictation-profiles",
            "settings-dictation-vocabulary-field", "settings-dictation-vocabulary-add",
            "settings-dictation-screen-vocabulary",
            "settings-dictation-dictionary-export", "settings-dictation-dictionary-import",
            "settings-dictation-corrections", "settings-dictation-edit-learning", "settings-dictation-caret-case"
        ], in: app)
        XCTAssertFalse(app.buttons["settings-dictation-dictionary-export"].isEnabled)
        XCTAssertTrue(app.buttons["settings-dictation-dictionary-import"].isEnabled)
        XCTAssertFalse(app.staticTexts["settings-dictation-dictionary-status"].exists)
        attachScreenshot(named: "pr-settings-tab-text")

        app.openSettingsTab(.polish)
        assertControlsExist([
            "settings-dictation-polish-engine", "settings-dictation-polish-cursor-context",
            "settings-dictation-polish-preview", "settings-dictation-recipes",
            "settings-dictation-recipe-new", "settings-dictation-translate", "settings-dictation-rewrite-hotkey"
        ], in: app)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-rewrite-taken").exists)
        attachScreenshot(named: "pr-settings-tab-polish")

        app.openSettingsTab(.history)
        assertControlsExist(["settings-dictation-history", "settings-dictation-stats"], in: app)

        app.openSettingsTab(.general)
        assertControlsExist([
            "settings-model-memory", "settings-model-memory-lightweight", "settings-model-memory-balanced",
            "settings-model-memory-always-ready", "settings-launch-at-login", "settings-version"
        ], in: app)
    }

    /// A system switch reports its own value.
    private func switchIsOn(_ element: XCUIElement) -> Bool {
        element.value as? Int == 1 || element.value as? String == "1"
    }

    func testTheIndicatorIsChosenByPicture() throws {
        let app = try launchEnabled()
        defer { finishUITestApplication(app) }
        let capsule = app.control(withIdentifier: "settings-dictation-indicator-capsule")
        let small = app.control(withIdentifier: "settings-dictation-compact")
        XCTAssertTrue(app.revealInSettings(small))
        XCTAssertTrue(capsule.isSelected, "The capsule with your words is the default")
        XCTAssertFalse(small.isSelected)
        let elapsed = app.control(withIdentifier: "settings-dictation-compact-elapsed")
        let backdrop = app.control(withIdentifier: "settings-dictation-compact-backdrop")
        XCTAssertTrue(app.revealInSettings(backdrop))
        XCTAssertFalse(elapsed.isEnabled, "The small indicator's looks wait while the capsule is chosen")
        XCTAssertFalse(backdrop.isEnabled)
        XCTAssertFalse(switchIsOn(elapsed), "Off by default")
        XCTAssertFalse(switchIsOn(backdrop), "Off by default")

        small.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { small.isSelected && !capsule.isSelected })
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { elapsed.isEnabled && backdrop.isEnabled })
        elapsed.click()
        backdrop.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(elapsed) && self.switchIsOn(backdrop) })
        attachScreenshot(named: "pr-indicator-settings")
    }

    func testTheTabsKeepTheirLookInDark() throws {
        let app = try launchEnabled(arguments: ["-AppleInterfaceStyle", "Dark"])
        defer { finishUITestApplication(app) }

        app.openSettingsTab(.polish)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-preview").waitForExistence(timeout: 5))
        attachScreenshot(named: "pr-settings-tab-polish-dark")

        app.openSettingsTab(.general)
        XCTAssertTrue(app.control(withIdentifier: "settings-open-notices").waitForExistence(timeout: 5))
        attachScreenshot(named: "pr-settings-tab-general-dark")
    }

    func testOpeningSettingsWithEditableReplacementsStaysAtTheTop() throws {
        let app = try launchEnabled(defaults: #""dictationTextMode":"clean""#)
        defer { finishUITestApplication(app) }

        let enabled = app.control(withIdentifier: "settings-dictation-enabled")

        XCTAssertTrue(enabled.waitForStableFrame(timeout: 5))
        app.openSettingsTab(.text)
        let mode = app.control(withIdentifier: "settings-dictation-text-mode")
        let trigger = app.control(withIdentifier: "settings-dictation-dict-trigger")
        XCTAssertTrue(mode.waitForStableFrame(timeout: 5), "No text field takes focus and scrolls the tab")
        XCTAssertTrue(trigger.isEnabled, "Clean mode makes the replacements editable")
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-edit-learning").isEnabled)
        XCTAssertLessThan(mode.frame.minY, trigger.frame.minY)
        XCTAssertLessThan(
            mode.frame.minY - app.control(withIdentifier: "settings-tab-text").frame.maxY, 60,
            "The first row sits right under the tabs")
    }

    func testTheRewriteShortcutTurnsOnWithoutAConflict() throws {
        let app = try launchEnabled()
        defer { finishUITestApplication(app) }
        let toggle = app.control(withIdentifier: "settings-dictation-rewrite-hotkey")
        XCTAssertTrue(app.revealInSettings(toggle, tab: .polish))
        XCTAssertTrue(toggle.label.contains("⌃⌥⌘R"), "The shortcut is read with the switch")
        XCTAssertFalse(toggle.value as? Int == 1 || toggle.value as? String == "1", "Off until chosen")

        toggle.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            toggle.value as? Int == 1 || toggle.value as? String == "1"
        })
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-rewrite-taken").exists)
    }

    func testThePasteLastShortcutTurnsOnWithoutAConflict() throws {
        let app = try launchEnabled()
        defer { finishUITestApplication(app) }
        let toggle = app.control(withIdentifier: "settings-dictation-paste-last-hotkey")
        XCTAssertTrue(app.revealInSettings(toggle, tab: .dictation))
        XCTAssertTrue(toggle.label.contains("⌃⌥⌘V"), "The shortcut is read with the switch")
        XCTAssertFalse(toggle.value as? Int == 1 || toggle.value as? String == "1", "Off until chosen")

        toggle.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            toggle.value as? Int == 1 || toggle.value as? String == "1"
        })
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-paste-last-taken").exists)
    }

    func testSecondaryShortcutStartsOffFlipsDefaultModeClearsAndFlagsConflict() throws {
        let off = try launchEnabled(defaults: #""dictationTextMode":"clean""#)
        defer { finishUITestApplication(off) }
        let recorder = off.control(withIdentifier: "settings-dictation-secondary-hotkey-recorder")
        XCTAssertTrue(off.revealInSettings(recorder, tab: .dictation))
        XCTAssertTrue(recorder.value as? String == (UITestLocale.environmentLocale == "es" ? "Apagado" : "Off"))
        XCTAssertFalse(off.control(withIdentifier: "settings-dictation-secondary-hotkey-clear").exists)
        XCTAssertFalse(off.control(withIdentifier: "settings-dictation-secondary-shortcut-unavailable").exists)
        let mode = off.control(withIdentifier: "settings-dictation-secondary-mode")
        XCTAssertTrue(mode.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: mode).contains(UITestLocale.environmentLocale == "es" ? "Pulir" : "Polish"))

        // Conflicting with default primary shortcut (⌃⌥⌘D: keyCode 2, modifiers 6400) shows warning and clear action.
        let conflict = try launchEnabled(
            defaults: #""dictationTextMode":"polish","secondaryDictationHotkeyKeyCode":2,"secondaryDictationHotkeyModifiers":6400,"secondaryDictationHotkeyLabel":"⌃⌥⌘D""#)
        defer { finishUITestApplication(conflict) }
        let warning = conflict.control(withIdentifier: "settings-dictation-secondary-shortcut-unavailable")
        XCTAssertTrue(conflict.revealInSettings(warning, tab: .dictation))
        XCTAssertTrue(renderedText(of: conflict.control(withIdentifier: "settings-dictation-secondary-mode"))
            .contains("Literal"))
        let clear = conflict.control(withIdentifier: "settings-dictation-secondary-hotkey-clear")
        XCTAssertTrue(clear.waitForHittable(timeout: 5))
        clear.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !clear.exists && !warning.exists })
    }

    func testPortavozSettingsArePreviewedAndImportedOnce() throws {
        let app = try launchEnabled(arguments: ["-seed-portavoz-preferences"])
        defer { finishUITestApplication(app) }
        let importRow = app.control(withIdentifier: "settings-portavoz-import")
        let confirm = app.control(withIdentifier: "settings-portavoz-import-confirm")
        XCTAssertTrue(app.revealInSettings(importRow, tab: .general))

        importRow.click()

        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5))
        // Language, sounds and the small indicator. Clean already shows, and shortcuts never import.
        XCTAssertEqual(app.staticTexts.matching(identifier: "settings-portavoz-import-item").count, 3)
        attachScreenshot(named: "pr-settings-portavoz-import")
        app.control(withIdentifier: "settings-portavoz-import-cancel").click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !confirm.exists })
        XCTAssertTrue(importRow.exists, "Cancel imports nothing")

        importRow.click()
        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5))
        confirm.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !importRow.exists }, "Nothing is left to import")
        app.openSettingsTab(.dictation)
        let sounds = app.control(withIdentifier: "settings-dictation-sounds")
        XCTAssertTrue(sounds.waitForExistence(timeout: 5))
        XCTAssertTrue(sounds.value as? Int == 1 || sounds.value as? String == "1")
    }

    func testPortavozImportMergesVocabularyAndShowsSkippedAtLimit() throws {
        let existingTerms = (1...99).map { "Existing\($0)" }.joined(separator: ", ")
        let app = try launchEnabled(
            defaults: #""customVocabulary":"\#(existingTerms)""#,
            arguments: ["-seed-portavoz-vocabulary"])
        defer { finishUITestApplication(app) }
        let importRow = app.control(withIdentifier: "settings-portavoz-import")
        let confirm = app.control(withIdentifier: "settings-portavoz-import-confirm")
        XCTAssertTrue(app.revealInSettings(importRow, tab: .general))

        importRow.click()

        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5))
        let items = app.staticTexts.matching(identifier: "settings-portavoz-import-item")
        XCTAssertEqual(items.count, 1)
        let vocabCount = app.control(withIdentifier: "settings-portavoz-import-vocabulary-count")
        XCTAssertTrue(vocabCount.waitForExistence(timeout: 5))
        XCTAssertEqual(renderedText(of: vocabCount), "0 of 1")
        let skipped = app.control(withIdentifier: "settings-portavoz-import-skipped")
        XCTAssertFalse(skipped.exists, "A slot is free")
        let vocabBoxes = app.checkBoxes.matching(identifier: "settings-portavoz-import-vocabulary-entry")
        XCTAssertEqual(vocabBoxes.count, 4)
        let secreteoBox = importCheckBox(in: app, identifier: "settings-portavoz-import-vocabulary-entry", matching: "Secreteo")
        let herdrBox = importCheckBox(in: app, identifier: "settings-portavoz-import-vocabulary-entry", matching: "Herdr")
        XCTAssertTrue(herdrBox.waitForStableFrame(timeout: 5))
        XCTAssertEqual(secreteoBox.value as? Int, 0)
        XCTAssertEqual(herdrBox.value as? Int, 0)
        XCTAssertTrue(confirm.isEnabled, "The replacements still import")

        herdrBox.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: vocabCount) == "1 of 1" })
        XCTAssertTrue(skipped.waitForExistence(timeout: 5))
        XCTAssertEqual(renderedText(of: skipped), "Vocabulary full: 3 not added.")
        XCTAssertFalse(secreteoBox.isEnabled)
        attachScreenshot(named: "pr-settings-portavoz-import-merge")

        confirm.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !confirm.exists })
        XCTAssertTrue(importRow.waitForStableFrame(timeout: 5), "Three terms still wait for room")
        importRow.click()

        let editDictionary = app.control(withIdentifier: "settings-portavoz-import-edit-dictionary")
        XCTAssertTrue(editDictionary.waitForStableFrame(timeout: 5))
        XCTAssertEqual(renderedText(of: skipped), "Vocabulary full: 3 not added.")
        XCTAssertEqual(items.count, 0)
        XCTAssertFalse(confirm.exists, "There is nothing to import")
        let waiting = app.descendants(matching: .any).matching(identifier: "settings-portavoz-import-vocabulary-entry")
        XCTAssertEqual(waiting.count, 3)
        let waitingLabels = waiting.allElementsBoundByIndex.map { renderedText(of: $0) }
        XCTAssertTrue(waitingLabels.contains("Secreteo"))
        XCTAssertFalse(waitingLabels.contains("Herdr"))
        attachScreenshot(named: "pr-settings-portavoz-import-full")

        editDictionary.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !editDictionary.exists })
        let removeButtons = app.buttons.matching(identifier: "settings-dictation-vocabulary-remove")
        XCTAssertTrue(removeButtons.firstMatch.waitForExistence(timeout: 5))
        let removeLabels = removeButtons.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(removeLabels.contains { $0.contains("Herdr") })
        XCTAssertFalse(removeLabels.contains { $0.contains("Secreteo") })
    }

    func testPortavozImportPickerInSpanish() throws {
        let existingTerms = (1...99).map { "Existing\($0)" }.joined(separator: ", ")
        let existingRules = (1...499).map { ["trigger": "r\($0)", "replacement": "R\($0)"] }
        let rulesJSON = String(decoding: try JSONSerialization.data(withJSONObject: existingRules), as: UTF8.self)
        let escapedRules = String(decoding: try JSONEncoder().encode(rulesJSON), as: UTF8.self)
        let app = try launchEnabled(
            defaults: #""customVocabulary":"\#(existingTerms)","dictationReplacements":\#(escapedRules)"#,
            arguments: ["-seed-portavoz-vocabulary"],
            language: "es")
        defer { finishUITestApplication(app) }
        let importRow = app.control(withIdentifier: "settings-portavoz-import")
        let confirm = app.control(withIdentifier: "settings-portavoz-import-confirm")
        XCTAssertTrue(app.revealInSettings(importRow, tab: .general))

        importRow.click()

        let vocabCount = app.control(withIdentifier: "settings-portavoz-import-vocabulary-count")
        let rulesCount = app.control(withIdentifier: "settings-portavoz-import-replacements-count")
        XCTAssertTrue(vocabCount.waitForStableFrame(timeout: 5))
        XCTAssertEqual(renderedText(of: vocabCount), "0 de 1")
        XCTAssertEqual(renderedText(of: rulesCount), "0 de 1")
        XCTAssertFalse(confirm.isEnabled, "Nothing is chosen")

        let ganchoBox = importCheckBox(
            in: app, identifier: "settings-portavoz-import-vocabulary-entry", matching: "Gancho")
        let portavosBox = importCheckBox(
            in: app, identifier: "settings-portavoz-import-replacements-entry", matching: "portavos → Portavoz")
        ganchoBox.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: vocabCount) == "1 de 1" })
        portavosBox.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: rulesCount) == "1 de 1" })
        let skippedTexts = app.staticTexts.matching(identifier: "settings-portavoz-import-skipped")
            .allElementsBoundByIndex.map { renderedText(of: $0) }
        XCTAssertEqual(
            skippedTexts, ["Vocabulario lleno: 3 sin agregar.", "Reemplazos de texto llenos: 2 sin agregar."])
        attachScreenshot(named: "pr-settings-portavoz-import-picker-es")

        confirm.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !confirm.exists })
        XCTAssertTrue(importRow.waitForStableFrame(timeout: 5))
        importRow.click()

        let editDictionary = app.control(withIdentifier: "settings-portavoz-import-edit-dictionary")
        XCTAssertTrue(editDictionary.waitForStableFrame(timeout: 5))
        let waitingLabels = ["vocabulary", "replacements"].flatMap { list in
            app.descendants(matching: .any).matching(identifier: "settings-portavoz-import-\(list)-entry")
                .allElementsBoundByIndex.map { renderedText(of: $0) }
        }
        XCTAssertTrue(waitingLabels.contains("Secreteo"))
        XCTAssertFalse(waitingLabels.contains("Gancho"))
        XCTAssertTrue(waitingLabels.contains("kognosus → Cognosos"))
        XCTAssertFalse(waitingLabels.contains("portavos → Portavoz"))
    }

    func testADownloadShowsHowFarItGot() throws {
        let app = try launch("-seed-model-download-held")
        defer { finishUITestApplication(app) }
        let download = app.control(withIdentifier: "settings-dictation-model-download")
        let progress = app.control(withIdentifier: "settings-dictation-model-progress")
        XCTAssertTrue(download.waitForStableFrame(timeout: 5))

        download.click()

        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        // The fixture stops at 40%, and macOS reports it as a fraction or a percentage.
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            (progress.value as? Double).map { abs($0 - 0.4) < 0.01 } == true || "\(progress.value ?? "")".contains("40")
        }, "\(progress.value ?? "nil")")
        attachScreenshot(named: "pr-settings-model-progress")
    }

    func testUltraIsDownloadedOnlyWhenAsked() throws {
        // Pin Ultra explicitly because <= 8 GB Macs (including CI VMs) default to standard Parakeet.
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"parakeetUltra""#,
            arguments: ["-seed-model-download-held"])
        defer { finishUITestApplication(app) }
        let engine = app.control(withIdentifier: "settings-dictation-engine")
        let download = app.control(withIdentifier: "settings-dictation-ultra-download")
        let progress = app.control(withIdentifier: "settings-dictation-ultra-progress")
        let ultra = app.control(withIdentifier: "settings-dictation-engine-ultra")
        XCTAssertTrue(app.revealInSettings(ultra))
        XCTAssertTrue(engine.exists)
        XCTAssertTrue(ultra.isSelected)
        XCTAssertTrue(renderedText(of: engine).contains("Parakeet Ultra"), "The group reads its choice")
        for other in ["settings-dictation-engine-parakeet", "settings-dictation-engine-apple"] {
            XCTAssertTrue(app.control(withIdentifier: other).exists, other)
            XCTAssertFalse(app.control(withIdentifier: other).isSelected, other)
        }
        XCTAssertTrue(app.revealInSettings(download), "Ultra is selected, and nothing has fetched it yet")
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-ultra-failed").exists)
        XCTAssertFalse(progress.exists)

        download.click()

        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        // The fixture stops Ultra at 40%, and macOS reports it as a fraction or a percentage.
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            (progress.value as? Double).map { abs($0 - 0.4) < 0.01 } == true || "\(progress.value ?? "")".contains("40")
        }, "\(progress.value ?? "nil")")
        attachScreenshot(named: "pr-settings-speech-engine")
    }

    func testAppleSpeechDownloadsOnlyTheDetector() throws {
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"appleSpeech""#, arguments: ["-seed-model-download-held"])
        defer { finishUITestApplication(app) }
        let download = app.control(withIdentifier: "settings-dictation-model-download")
        let progress = app.control(withIdentifier: "settings-dictation-model-progress")
        XCTAssertTrue(app.revealInSettings(download))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-ultra-download").exists)

        download.click()

        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        // The fixture holds the detector alone at 20%; with Parakeet in the set it would read 40%.
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            if let fraction = progress.value as? Double { return abs(fraction - 0.2) < 0.01 }
            let percent = "\(progress.value ?? "")".trimmingCharacters(in: .whitespaces)
            return percent == "20%" || percent == "20 %"
        }, "\(progress.value ?? "nil")")
        attachScreenshot(named: "pr-settings-apple-speech")
    }

    func testAppleSpeechOffersOnlyConcreteLanguages() throws {
        let app = try launchEnabled(defaults: #""dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"auto""#)
        defer { finishUITestApplication(app) }
        let language = app.control(withIdentifier: "settings-dictation-language")
        XCTAssertTrue(app.revealInSettings(language))
        XCTAssertTrue(language.waitForHittable(timeout: 5))
        language.click()
        let spanish = UITestLocale.environmentLocale == "es"
        XCTAssertTrue(app.menuItems[spanish ? "Inglés" : "English"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems[spanish ? "Español" : "Spanish"].exists)
        XCTAssertFalse(app.menuItems[spanish ? "Automático" : "Automatic"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-language").exists)
    }

    func testFreeingTheModelSoonRulesOutAlwaysReady() throws {
        let app = try launchEnabled()
        defer { finishUITestApplication(app) }
        let lightweight = app.control(withIdentifier: "settings-model-memory-lightweight")
        let balanced = app.control(withIdentifier: "settings-model-memory-balanced")
        let alwaysReady = app.control(withIdentifier: "settings-model-memory-always-ready")
        XCTAssertTrue(app.revealInSettings(lightweight, tab: .general))
        XCTAssertTrue(alwaysReady.isSelected)
        XCTAssertFalse(lightweight.isSelected)

        lightweight.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { lightweight.isSelected && !alwaysReady.isSelected })
        balanced.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { balanced.isSelected && !lightweight.isSelected })
        alwaysReady.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { alwaysReady.isSelected && !balanced.isSelected })
    }

    func testChoosingAShortcutShowsItAndOffersTheDefaultBack() throws {
        let app = try launchEnabled()
        defer { finishUITestApplication(app) }
        let recorder = app.control(withIdentifier: "settings-dictation-hotkey-recorder")
        try requireForeground(app)

        recorder.click()
        app.typeKey("j", modifierFlags: [.control, .option, .command])

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: recorder).contains("⌃⌥⌘J") })
        let useDefault = app.control(withIdentifier: "settings-dictation-shortcut-default")
        XCTAssertTrue(useDefault.waitForExistence(timeout: 5))

        useDefault.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: recorder).contains("⌃⌥⌘D") })
    }

    func testPauseLengthAndTheFnNoteAppearWithTheirChoices() throws {
        let app = try launchEnabled(defaults: #""dictationModifierKey":"function","dictationAutoStop":true"#)
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-auto-stop-pause").waitForExistence(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-modifier-fn-note").exists)
    }

    func testAMouseButtonCanBeCleared() throws {
        let app = try launchEnabled(defaults: #""dictationMouseButton":3"#)
        defer { finishUITestApplication(app) }
        let clear = app.control(withIdentifier: "settings-dictation-mouse-clear")
        XCTAssertTrue(clear.waitForExistence(timeout: 5))

        clear.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !clear.exists })
    }

    func testAReplacementCanBeAddedAndRemovedInCleanMode() throws {
        let app = try launchEnabled(defaults: #""dictationTextMode":"clean""#)
        defer { finishUITestApplication(app) }
        try requireForeground(app)
        let trigger = app.control(withIdentifier: "settings-dictation-dict-trigger")
        XCTAssertTrue(app.revealInSettings(trigger, tab: .text))

        trigger.click()
        trigger.typeText("portabos, portavos, portavoz app\r")
        app.typeText("Portavoz\r")

        let removeButtons = app.descendants(matching: .any).matching(identifier: "settings-dictation-dict-remove")
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { removeButtons.count == 3 })
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-dict-add-heard").exists)
        attachScreenshot(named: "pr-settings-text-replacements")

        for remaining in [2, 1, 0] {
            removeButtons.element(boundBy: 0).click()
            XCTAssertTrue(waitForUITestCondition(timeout: 5) { removeButtons.count == remaining })
        }
    }

    func testAReplacementCanOnlyBeRemovedInLiteralMode() throws {
        let rules = #"[{\"trigger\":\"portavos\",\"replacement\":\"Portavoz\"}]"#
        let app = try launchEnabled(
            defaults: #""dictationTextMode":"literal","dictationReplacements":"\#(rules)""#)
        defer { finishUITestApplication(app) }
        let remove = app.control(withIdentifier: "settings-dictation-dict-remove")
        XCTAssertTrue(app.revealInSettings(remove, tab: .text))
        attachScreenshot(named: "pr-settings-text-replacements-literal")
        for identifier in ["trigger", "replacement", "add", "add-heard"] {
            XCTAssertFalse(app.control(withIdentifier: "settings-dictation-dict-\(identifier)").isEnabled, identifier)
        }
        XCTAssertTrue(remove.isEnabled, "A full list needs room in every mode")

        remove.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !remove.exists })
    }

    func testAFullVocabularyShowsItsLimitAndTakesNoNewTerm() throws {
        let terms = (1...100).map { "term\($0)" }.joined(separator: ", ")
        let app = try launchEnabled(defaults: #""customVocabulary":"\#(terms)""#)
        defer { finishUITestApplication(app) }
        let field = app.control(withIdentifier: "settings-dictation-vocabulary-field")
        app.openSettingsTab(.text)
        try requireForeground(app)
        // A hundred rows are taller than the usual search.
        app.control(withIdentifier: "settings-root").scroll(byDeltaX: 0, deltaY: -2_400)
        XCTAssertTrue(app.revealInSettings(field))
        XCTAssertTrue(app.staticTexts["settings-dictation-vocabulary-limit"].exists)
        XCTAssertFalse(app.staticTexts["settings-dictation-dict-limit"].exists)

        field.click()
        field.typeText("Kubernetes")

        XCTAssertFalse(app.buttons["settings-dictation-vocabulary-add"].isEnabled)
        attachScreenshot(named: "pr-settings-vocabulary-limit")
    }

    func testAVocabularyPasteThatWouldNotFitShowsTheLimit() throws {
        let terms = (1...99).map { "term\($0)" }.joined(separator: ", ")
        let app = try launchEnabled(defaults: #""customVocabulary":"\#(terms)""#)
        defer { finishUITestApplication(app) }
        let field = app.control(withIdentifier: "settings-dictation-vocabulary-field")
        let limit = app.staticTexts["settings-dictation-vocabulary-limit"]
        app.openSettingsTab(.text)
        try requireForeground(app)
        app.control(withIdentifier: "settings-root").scroll(byDeltaX: 0, deltaY: -2_400)
        XCTAssertTrue(app.revealInSettings(field))
        XCTAssertFalse(limit.exists)

        field.click()
        field.typeText("Kubernetes, Grafana")

        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-dictation-vocabulary-add"].isEnabled)
    }

    func testAVocabularyTermCanBeRemoved() throws {
        let app = try launchEnabled(defaults: #""customVocabulary":"Secreteo""#)
        defer { finishUITestApplication(app) }
        let remove = app.control(withIdentifier: "settings-dictation-vocabulary-remove")
        XCTAssertTrue(app.revealInSettings(remove, tab: .text))

        remove.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !remove.exists })
    }

    func testScreenVocabularyStartsOffAndTogglesInCleanMode() throws {
        let literalApp = try launchEnabled(defaults: #""dictationTextMode":"literal""#)
        let disabledToggle = literalApp.control(withIdentifier: "settings-dictation-screen-vocabulary")
        XCTAssertTrue(literalApp.revealInSettings(disabledToggle, tab: .text))
        XCTAssertFalse(disabledToggle.isEnabled)
        finishUITestApplication(literalApp)

        let app = try launchEnabled(defaults: #""dictationTextMode":"clean""#)
        defer { finishUITestApplication(app) }
        let toggle = app.control(withIdentifier: "settings-dictation-screen-vocabulary")
        XCTAssertTrue(app.revealInSettings(toggle, tab: .text))
        XCTAssertTrue(toggle.isEnabled)
        XCTAssertFalse(switchIsOn(toggle))

        toggle.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(toggle) })
    }

    func testCursorContextStartsOffAndTogglesInPolishMode() throws {
        let otherServer = #""dictationPolishEngine":"ollama","dictationPolishLocalServerPreset":"lmStudio","#
            + #""dictationPolishOtherServersAccepted":true"#
        let unavailable = [
            #""dictationTextMode":"literal""#, #""dictationTextMode":"clean""#,
            #""dictationTextMode":"polish",\#(otherServer)"#
        ]
        for defaults in unavailable {
            let app = try launchEnabled(defaults: defaults)
            let disabledToggle = app.control(withIdentifier: "settings-dictation-polish-cursor-context")
            XCTAssertTrue(app.revealInSettings(disabledToggle, tab: .polish))
            XCTAssertFalse(disabledToggle.isEnabled)
            finishUITestApplication(app)
        }

        let leftOn = try launchEnabled(
            defaults: #""dictationTextMode":"polish","dictationPolishCursorContext":true,\#(otherServer)"#)
        let onToggle = leftOn.control(withIdentifier: "settings-dictation-polish-cursor-context")
        XCTAssertTrue(leftOn.revealInSettings(onToggle, tab: .polish))
        XCTAssertTrue(switchIsOn(onToggle))
        onToggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !self.switchIsOn(onToggle) && !onToggle.isEnabled })
        finishUITestApplication(leftOn)

        let app = try launchEnabled(defaults: #""dictationTextMode":"polish""#)
        defer { finishUITestApplication(app) }
        let toggle = app.control(withIdentifier: "settings-dictation-polish-cursor-context")
        XCTAssertTrue(app.revealInSettings(toggle, tab: .polish))
        XCTAssertTrue(toggle.isEnabled)
        XCTAssertFalse(switchIsOn(toggle))

        toggle.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(toggle) })
    }

    func testAMalformedShortcutIsRecovered() throws {
        let app = try launchEnabled(defaults: #""dictationHotkeyKeyCode":-1"#)
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-shortcut-recovered").waitForExistence(timeout: 5))
    }

    func testMissingPermissionsOfferTheirOwnActions() throws {
        let app = try launch("-seed-dictation-permissions-missing")
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-microphone").waitForExistence(timeout: 5))
        let allow = app.control(withIdentifier: "settings-dictation-accessibility")
        XCTAssertTrue(allow.exists)

        allow.click()

        let guide = app.control(withIdentifier: "accessibility-guide")
        XCTAssertTrue(guide.waitForExistence(timeout: 5), "The icon to drag floats beside System Settings")
        XCTAssertTrue(app.control(withIdentifier: "accessibility-guide-icon").exists)
        attachScreenshot(named: "pr-accessibility-guide")
        app.control(withIdentifier: "accessibility-guide-close").click()
        XCTAssertTrue(guide.waitForDisappearance(timeout: 5))
    }

    func testUnfinishedPracticeIsNamedInTheHeader() throws {
        let app = try launchEnabled(arguments: ["-seed-dictation-practice-missing"])
        defer { finishUITestApplication(app) }

        let practice = app.control(withIdentifier: "settings-dictation-practice-missing")
        XCTAssertTrue(practice.waitForExistence(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-practice-field").exists, "Right below it")
    }

    func testAFreeFnKeyNeedsNoNote() throws {
        let app = try launchEnabled(arguments: ["-seed-fn-key-free"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-modifier-key").waitForExistence(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-modifier-double-tap").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-modifier-fn-note").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-modifier-fn-settings").exists)
    }

    func testModifierDoubleTapSwitchHidesWhenKeyIsOffAndPreservesSavedPreference() throws {
        let app = try launchEnabled(arguments: ["-seed-fn-key-free"])
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        let spanish = UITestLocale.environmentLocale == "es"
        let picker = app.control(withIdentifier: "settings-dictation-modifier-key")
        let doubleTap = app.control(withIdentifier: "settings-dictation-modifier-double-tap")
        XCTAssertTrue(app.revealInSettings(doubleTap))
        XCTAssertFalse(switchIsOn(doubleTap), "Double-tap is opt-in and off by default")

        doubleTap.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(doubleTap) })

        XCTAssertTrue(app.revealInSettings(picker))
        picker.click()
        let offItem = app.menuItems[spanish ? "Apagado" : "Off"]
        XCTAssertTrue(offItem.waitForExistenceFast(timeout: 5))
        attachScreenshot(named: "pr-settings-menu-open")
        offItem.click()
        XCTAssertTrue(doubleTap.waitForDisappearance(timeout: 5), "Hidden instead of disabled when key is Off")
        XCTAssertFalse(doubleTap.exists)

        picker.click()
        let rightOptionItem = app.menuItems[spanish ? "Option derecha" : "Right Option"]
        XCTAssertTrue(rightOptionItem.waitForExistenceFast(timeout: 5))
        rightOptionItem.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            (picker.value as? String) == (spanish ? "Option derecha" : "Right Option")
        }, "The closed menu shows the choice")
        let restored = app.control(withIdentifier: "settings-dictation-modifier-double-tap")
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertTrue(switchIsOn(restored), "Selecting a key again restores the saved double-tap preference")
    }

    func testSystemDictationShortcutConflictNoteFollowsDoubleTapAndKey() throws {
        let app = try launchEnabled(
            arguments: ["-seed-fn-key-free", "-seed-system-dictation-double-tap-right-command"])
        defer { finishUITestApplication(app) }
        try requireForeground(app)

        let spanish = UITestLocale.environmentLocale == "es"
        let picker = app.control(withIdentifier: "settings-dictation-modifier-key")
        let doubleTap = app.control(withIdentifier: "settings-dictation-modifier-double-tap")
        let conflict = app.control(withIdentifier: "settings-dictation-modifier-double-tap-conflict")
        let settings = app.control(withIdentifier: "settings-dictation-modifier-double-tap-settings")

        // Fn selected with double-tap on does not collide with Right Command Twice.
        XCTAssertTrue(app.revealInSettings(doubleTap))
        doubleTap.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(doubleTap) })
        XCTAssertFalse(conflict.exists)
        XCTAssertFalse(settings.exists)

        // Switching to Right Command with double-tap off shows no warning yet.
        doubleTap.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !self.switchIsOn(doubleTap) })
        XCTAssertTrue(app.revealInSettings(picker))
        picker.click()
        let rightCommandItem = app.menuItems[spanish ? "Command derecha" : "Right Command"]
        XCTAssertTrue(rightCommandItem.waitForExistenceFast(timeout: 5))
        rightCommandItem.click()
        XCTAssertFalse(conflict.exists)

        // Turning double-tap on for Right Command shows the warning and its Keyboard Settings link.
        doubleTap.click()
        XCTAssertTrue(conflict.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.exists)

        // Turning double-tap off hides the warning, and switching to Right Option or Off hides it too.
        doubleTap.click()
        XCTAssertTrue(conflict.waitForDisappearance(timeout: 5))
        XCTAssertFalse(settings.exists)
        doubleTap.click()
        XCTAssertTrue(conflict.waitForExistence(timeout: 5))

        picker.click()
        let rightOptionItem = app.menuItems[spanish ? "Option derecha" : "Right Option"]
        XCTAssertTrue(rightOptionItem.waitForExistenceFast(timeout: 5))
        rightOptionItem.click()
        XCTAssertTrue(conflict.waitForDisappearance(timeout: 5))

        picker.click()
        let offItem = app.menuItems[spanish ? "Apagado" : "Off"]
        XCTAssertTrue(offItem.waitForExistenceFast(timeout: 5))
        offItem.click()
        XCTAssertFalse(conflict.exists)
    }

    func testCombinedGlobeAndSystemDictationNotesShowOnlyOneKeyboardSettingsLink() throws {
        let app = try launchEnabled(
            defaults: #""dictationModifierDoubleTap":true"#,
            arguments: ["-seed-system-dictation-double-tap-fn"])
        defer { finishUITestApplication(app) }

        let conflict = app.control(withIdentifier: "settings-dictation-modifier-double-tap-conflict")
        let doubleTapSettings = app.control(withIdentifier: "settings-dictation-modifier-double-tap-settings")
        let fnNote = app.control(withIdentifier: "settings-dictation-modifier-fn-note")
        let fnSettings = app.control(withIdentifier: "settings-dictation-modifier-fn-settings")

        XCTAssertTrue(conflict.waitForExistence(timeout: 5))
        XCTAssertTrue(fnNote.exists)
        XCTAssertTrue(fnSettings.exists)
        XCTAssertFalse(doubleTapSettings.exists, "Only one Open Keyboard Settings link shows when both notes appear")
    }

    func testPracticeIsNotNamedBeforeTheModelIsInstalled() throws {
        let app = try launchEnabled(arguments: ["-seed-dictation-practice-missing", "-seed-model-download-held"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-model-download").waitForExistence(timeout: 5))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-practice-field").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-practice-missing").exists, "Nothing below yet")
    }

    func testAnOlderPortavozGetsOneInstructionAndNoDictate() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments.append("-seed-dictation-legacy-peer")
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        XCTAssertFalse(app.buttons["menu-bar-dictate"].exists)

        app.buttons["menu-settings"].click()

        let message = app.control(withIdentifier: "settings-dictation-unavailable")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(of: message).contains("Portavoz"))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-reset").exists, "Only a corrupt file resets")
    }

    func testACorruptOwnershipFileCanBeResetAndDictationTakenAgain() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments.append("-seed-dictation-corrupt-ownership")
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        XCTAssertFalse(app.buttons["menu-bar-dictate"].exists)

        app.buttons["menu-settings"].click()

        let reset = app.control(withIdentifier: "settings-dictation-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-unavailable").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-take-ownership").exists)

        reset.click()

        let take = app.control(withIdentifier: "settings-dictation-take-ownership")
        XCTAssertTrue(take.waitForExistence(timeout: 5), "A reset leaves no owner, so the user chooses again")
        XCTAssertFalse(reset.exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-unavailable").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-reset-failed").exists)

        take.click()

        XCTAssertTrue(app.buttons["menu-bar-dictate"].waitForExistence(timeout: 5))
    }

    func testWithNoOwnerTheMenuOffersToTakeDictation() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        // The board draws this state dark.
        app.launchArguments += ["-seed-dictation-no-owner", "-AppleInterfaceStyle", "Dark"]
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }

        let take = app.buttons["menu-bar-take-ownership"]
        let title = app.control(withIdentifier: "menu-state-title")
        XCTAssertTrue(
            take.waitForStableFrame(timeout: 30), "The ownership button cannot be clicked: exists \(take.exists)")
        XCTAssertFalse(app.buttons["menu-bar-dictate"].exists)
        XCTAssertFalse(app.buttons["menu-bar-set-up-dictation"].exists, "Setup is done; only ownership is missing")
        XCTAssertTrue(renderedText(of: title).contains("Standing by"), renderedText(of: title))
        attachScreenshot(named: "pr-menu-standing-by")

        take.click()

        XCTAssertTrue(
            app.buttons["menu-bar-dictate"].waitForExistence(timeout: 5),
            "Dictation was not taken; the menu says \(renderedText(of: title))")
        XCTAssertFalse(take.exists)
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { renderedText(of: title).contains("Ready") }, renderedText(of: title))
    }

    func testAllPermissionsGrantedOfferNoActions() throws {
        let app = try launch()
        defer { finishUITestApplication(app) }

        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-microphone").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-accessibility").exists)
    }

    func testAppleSpeechPreparesGlobalAndProfileAssets() throws {
        let profiles = #"[{\"bundleIdentifier\":\"net.whatsapp.WhatsApp\",\"mode\":\"clean\",\"language\":\"es\"}]"#
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"en","dictationApplicationTextProfiles":"\#(profiles)""#,
            arguments: ["-seed-apple-speech-missing"])
        defer { finishUITestApplication(app) }

        let prepareEN = app.buttons["settings-dictation-apple-speech-prepare-en"]
        let prepareES = app.buttons["settings-dictation-apple-speech-prepare-es"]
        XCTAssertTrue(prepareEN.waitForExistence(timeout: 5))
        XCTAssertTrue(prepareES.waitForExistence(timeout: 5))
        app.activate()
        XCTAssertTrue(app.revealInSettings(prepareEN))
        XCTAssertTrue(app.revealInSettings(prepareES))
        XCTAssertTrue(prepareES.waitForStableFrame(timeout: 5))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-apple-speech-progress").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-apple-speech-failed").exists)
        attachScreenshot(named: "pr-settings-apple-speech-assets")

        prepareES.click()
        XCTAssertTrue(prepareES.waitForDisappearance(timeout: 5))
        XCTAssertTrue(prepareEN.exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-apple-speech-failed").exists)
    }

    func testAskingForVocabularyOffersItsModel() throws {
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"en""#,
            arguments: ["-seed-apple-speech-vocabulary-missing"])
        defer { finishUITestApplication(app) }
        let vocabulary = app.control(withIdentifier: "settings-dictation-apple-speech-vocabulary")
        let prepare = app.buttons["settings-dictation-apple-speech-prepare-en"]
        XCTAssertTrue(app.revealInSettings(vocabulary))
        XCTAssertFalse(prepare.exists)

        vocabulary.click()

        XCTAssertTrue(prepare.waitForExistence(timeout: 5))
        attachScreenshot(named: "pr-settings-apple-speech-vocabulary")
        prepare.click()
        XCTAssertTrue(prepare.waitForDisappearance(timeout: 5))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-apple-speech-failed").exists)
    }

    func testAppleSpeechAssetPreparationShowsProgressThenFailure() throws {
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"en""#,
            arguments: ["-seed-apple-speech-install-fails"])
        defer { finishUITestApplication(app) }

        let prepareEN = app.buttons["settings-dictation-apple-speech-prepare-en"]
        let progress = app.control(withIdentifier: "settings-dictation-apple-speech-progress")
        let failed = app.control(withIdentifier: "settings-dictation-apple-speech-failed")
        XCTAssertTrue(prepareEN.waitForExistence(timeout: 5))
        app.activate()
        XCTAssertTrue(app.revealInSettings(prepareEN))
        XCTAssertTrue(prepareEN.waitForStableFrame(timeout: 5))
        prepareEN.click()

        XCTAssertTrue(progress.waitForExistence(timeout: 2))
        XCTAssertFalse(prepareEN.exists)
        XCTAssertTrue(failed.waitForExistence(timeout: 10))
        XCTAssertTrue(progress.waitForDisappearance(timeout: 2))
        XCTAssertTrue(prepareEN.waitForExistence(timeout: 2))
        attachScreenshot(named: "pr-settings-apple-speech-asset-failure")
    }

    func testAppleSpeechIsNotOfferedBeforeMacOS26() throws {
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"en""#,
            arguments: ["-simulate-macos-before-26"])
        defer { finishUITestApplication(app) }

        XCTAssertTrue(app.revealInSettings(app.control(withIdentifier: "settings-dictation-engine-parakeet")))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-engine-ultra").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-engine-apple").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-apple-speech-vocabulary").exists)
    }

    func testAppleSpeechUnavailableShowsWhy() throws {
        let app = try launchEnabled(
            defaults: #""dictationLiveSpeechEngine":"appleSpeech","dictationLanguage":"en""#,
            arguments: [
                "-AppleInterfaceStyle", "Light", "-NSRequiresAquaSystemAppearance", "YES",
                "-simulate-no-apple-speech"
            ])
        defer { finishUITestApplication(app) }

        let unavailable = app.control(withIdentifier: "settings-dictation-apple-speech-unavailable")
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertTrue(app.revealInSettings(unavailable))
        app.control(withIdentifier: "settings-root").scroll(byDeltaX: 0, deltaY: -450)
        XCTAssertFalse(app.buttons["settings-dictation-apple-speech-prepare-en"].exists)
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "pr-settings-apple-speech-unavailable"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testHoldSpaceToMuteTogglesAndShowsMissingAccessibilityNotice() throws {
        let grantedApp = try launchEnabled()
        XCTAssertTrue(grantedApp.prepareForInteraction())
        let grantedToggle = grantedApp.control(withIdentifier: "settings-dictation-hold-space-mute")
        XCTAssertTrue(grantedApp.revealInSettings(grantedToggle))
        XCTAssertFalse(switchIsOn(grantedToggle), "Hold Space to Mute is opt-in and off by default")
        XCTAssertFalse(grantedApp.control(withIdentifier: "settings-dictation-hold-space-mute-unavailable").exists)

        grantedToggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(grantedToggle) })
        XCTAssertFalse(grantedApp.control(withIdentifier: "settings-dictation-hold-space-mute-unavailable").exists)

        grantedToggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !self.switchIsOn(grantedToggle) })
        finishUITestApplication(grantedApp)

        let missingApp = try launchEnabled(arguments: ["-seed-dictation-permissions-missing"])
        defer { finishUITestApplication(missingApp) }
        XCTAssertTrue(missingApp.prepareForInteraction())
        let toggle = missingApp.control(withIdentifier: "settings-dictation-hold-space-mute")
        let notice = missingApp.control(withIdentifier: "settings-dictation-hold-space-mute-unavailable")
        XCTAssertTrue(missingApp.revealInSettings(toggle))
        XCTAssertFalse(notice.exists)

        toggle.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { self.switchIsOn(toggle) })
        XCTAssertTrue(notice.waitForExistence(timeout: 5))

        toggle.click()
        XCTAssertTrue(notice.waitForDisappearance(timeout: 5))
    }

    func testUnreadableReplacementsAreKeptUntilTheirReset() throws {
        let app = try launchEnabled(
            defaults: #""dictationTextMode":"clean","dictationReplacements":"not json""#,
            arguments: ["-seed-portavoz-vocabulary"])
        defer { finishUITestApplication(app) }
        let importRow = app.control(withIdentifier: "settings-portavoz-import")
        let confirm = app.control(withIdentifier: "settings-portavoz-import-confirm")
        XCTAssertTrue(app.revealInSettings(importRow, tab: .general))

        importRow.click()

        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5))
        let items = app.staticTexts.matching(identifier: "settings-portavoz-import-item")
        XCTAssertEqual(items.count, 1, "Only Vocabulary is offered")
        let skipped = app.control(withIdentifier: "settings-portavoz-import-skipped")
        XCTAssertEqual(
            renderedText(of: skipped), "Your saved Text Replacements could not be read, so none were added.")
        attachScreenshot(named: "pr-portavoz-import-replacements-unreadable")

        confirm.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { !confirm.exists })
        XCTAssertTrue(importRow.waitForStableFrame(timeout: 5))
        importRow.click()
        let editDictionary = app.control(withIdentifier: "settings-portavoz-import-edit-dictionary")
        XCTAssertTrue(editDictionary.waitForStableFrame(timeout: 5))
        editDictionary.click()

        let notice = app.control(withIdentifier: "settings-dictation-dict-invalid")
        let reset = app.control(withIdentifier: "settings-dictation-dict-reset")
        let trigger = app.control(withIdentifier: "settings-dictation-dict-trigger")
        XCTAssertTrue(app.revealInSettings(reset, tab: .text))
        XCTAssertTrue(notice.exists)
        XCTAssertFalse(trigger.exists)
        attachScreenshot(named: "pr-settings-replacements-unreadable")

        reset.click()

        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
        XCTAssertFalse(notice.exists)
    }
    func testUnreadableRecipesAreKeptUntilTheirReset() throws {
        let app = try launchEnabled(
            defaults: #""dictationRecipes":"not json""#, arguments: ["-seed-portavoz-recipes"])
        defer { finishUITestApplication(app) }
        let importRow = app.control(withIdentifier: "settings-portavoz-import")
        let edit = app.control(withIdentifier: "settings-portavoz-import-edit-recipes")
        let confirm = app.control(withIdentifier: "settings-portavoz-import-confirm")
        let items = app.staticTexts.matching(identifier: "settings-portavoz-import-item")
        XCTAssertTrue(app.revealInSettings(importRow, tab: .general))

        importRow.click()

        XCTAssertTrue(edit.waitForStableFrame(timeout: 5))
        XCTAssertFalse(confirm.exists, "There is nothing to import")
        XCTAssertEqual(items.count, 0)
        XCTAssertEqual(
            renderedText(of: app.control(withIdentifier: "settings-portavoz-import-skipped")),
            "Your saved Polish Recipes could not be read, so none were added.")
        attachScreenshot(named: "pr-portavoz-import-recipes-unreadable")

        edit.click()

        let reset = app.control(withIdentifier: "settings-dictation-recipe-reset")
        XCTAssertTrue(app.revealInSettings(reset, tab: .polish))
        reset.click()
        XCTAssertTrue(reset.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.revealInSettings(importRow, tab: .general))
        importRow.click()

        XCTAssertTrue(confirm.waitForStableFrame(timeout: 5), "The reset list takes the recipes")
        XCTAssertEqual(items.count, 1)
        XCTAssertFalse(app.control(withIdentifier: "settings-portavoz-import-skipped").exists)
    }

    func testExportIsRefusedWhileReplacementsAreUnreadable() throws {
        let app = try launchEnabled(
            defaults: #""customVocabulary":"Secreteo","dictationReplacements":"not json""#)
        defer { finishUITestApplication(app) }
        let export = app.buttons["settings-dictation-dictionary-export"]
        let status = app.control(withIdentifier: "settings-dictation-dictionary-status")
        XCTAssertTrue(app.revealInSettings(export, tab: .text))
        XCTAssertFalse(status.exists)

        export.click()

        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(
            renderedText(of: status),
            "Your saved Text Replacements could not be read, so the dictionary was not exported.")
        XCTAssertEqual(app.sheets.count, 0, "Refused before asking where to save")
        attachScreenshot(named: "pr-settings-dictionary-export-refused")
    }
}
