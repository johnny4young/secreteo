import XCTest

/// Polish runs a deterministic fixture rewrite; no engine, model or network is involved.
final class DictationPolishUITests: SecreteoUITestCase {

    @MainActor
    func testPolishIsOfferedInSettingsWithAnOllamaModel() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"polish","dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-models"])
        defer { finishUITestApplication(app) }
        let mode = app.control(withIdentifier: "settings-dictation-text-mode")
        XCTAssertTrue(app.revealInSettings(mode, tab: .text))
        XCTAssertTrue(renderedText(of: mode).contains("Polish"))
        let model = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(app.revealInSettings(model, tab: .polish))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-engine").exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-engine-ollama").isSelected)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-engine-apple").isSelected)
        XCTAssertTrue(renderedText(of: model).contains("None"))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-missing").exists)

        model.click()
        let qwen = app.menuItems["qwen3:8b"]
        XCTAssertTrue(qwen.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems["llama3.2:3b"].exists)
        qwen.click()

        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: model).contains("qwen3:8b") })
        attachScreenshot(named: "pr-settings-polish-ollama")
    }

    @MainActor
    func testCloudModelsAreExcludedFromOllamaPickerAndNoted() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationTextMode":"polish","dictationPolishEngine":"ollama""#,
            arguments: ["-seed-ollama-cloud-models"])
        defer { finishUITestApplication(app) }
        let model = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(app.revealInSettings(model, tab: .polish))
        let cloudNote = app.control(withIdentifier: "settings-dictation-polish-ollama-cloud-hidden")
        XCTAssertTrue(cloudNote.waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(of: cloudNote).contains("Cloud models are not listed."))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-remote-selected").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-cloud-hidden")

        model.click()
        XCTAssertTrue(app.menuItems["qwen3:8b"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems["llama3.2:latest"].exists)
        XCTAssertFalse(app.menuItems["gemma4:cloud"].exists)
        app.menuItems["qwen3:8b"].click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: model).contains("qwen3:8b") })
    }

    @MainActor
    func testCloudOnlyServerHidesPickerAndShowsEmptyHintAndCloudNote() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama""#,
            arguments: ["-seed-ollama-cloud-only"])
        defer { finishUITestApplication(app) }
        let empty = app.control(withIdentifier: "settings-dictation-polish-ollama-empty")
        XCTAssertTrue(app.revealInSettings(empty, tab: .polish))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-model").exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-retry").exists)
        let cloudNote = app.control(withIdentifier: "settings-dictation-polish-ollama-cloud-hidden")
        XCTAssertTrue(cloudNote.exists)
        XCTAssertTrue(renderedText(of: cloudNote).contains("Cloud models are not listed."))
        attachScreenshot(named: "pr-settings-polish-ollama-cloud-only")
    }

    @MainActor
    func testSavedCloudModelShowsCloudWarningInSettings() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOllamaModel":"gemma4:cloud""#,
            arguments: ["-seed-ollama-cloud-models"])
        defer { finishUITestApplication(app) }
        let model = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(app.revealInSettings(model, tab: .polish))
        XCTAssertTrue(renderedText(of: model).contains("gemma4:cloud (Cloud)"))
        let warning = app.control(withIdentifier: "settings-dictation-polish-ollama-remote-selected")
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(of: warning).contains("Polish only uses models on this Mac."))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-cloud-hidden").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-remote-selected")
    }

    @MainActor
    func testUntaggedSavedLocalModelMatchesLatestTagInPicker() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOllamaModel":"llama3.2""#,
            arguments: ["-seed-ollama-cloud-models"])
        defer { finishUITestApplication(app) }
        let model = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(app.revealInSettings(model, tab: .polish))
        XCTAssertTrue(renderedText(of: model).contains("llama3.2:latest"))
        XCTAssertFalse(renderedText(of: model).contains("Not Installed"))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-remote-selected").exists)
    }

    @MainActor
    func testARecipeCanBeCreatedAndChosenAsTheDefault() throws {
        let app = try XCUIApplication.launchSettings(#""dictationTextMode":"literal","dictationRecipes":"[]""#)
        defer { finishUITestApplication(app) }
        app.openSettingsTab(.polish)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-recipes").waitForExistence(timeout: 5))
        let new = app.buttons["settings-dictation-recipe-new"]
        XCTAssertTrue(app.revealInSettings(new), "The recipes show without opening anything")
        XCTAssertTrue(app.buttons["settings-dictation-recipe-duplicate-builtin.bullets"].exists)
        XCTAssertTrue(renderedText(of: app.control(withIdentifier: "settings-dictation-recipe-builtin.bullets"))
            .contains("Bullet list"))
        app.buttons["settings-dictation-recipe-duplicate-builtin.bullets"].click()
        let name = app.textFields["dictation-recipe-name"]
        XCTAssertTrue(name.waitForHittable(timeout: 5))
        XCTAssertTrue(renderedText(of: name).contains("Bullet list"), "A copy starts from the built-in")
        app.buttons["dictation-recipe-cancel"].click()
        XCTAssertTrue(name.waitForDisappearance(timeout: 5))
        new.click()
        XCTAssertTrue(name.waitForHittable(timeout: 5))
        XCTAssertFalse(app.buttons["dictation-recipe-save"].isEnabled, "A recipe needs a name and an instruction")
        name.click()
        let nameCount = app.staticTexts["dictation-recipe-name-count"]
        XCTAssertFalse(nameCount.exists)
        name.typeText(String(repeating: "x", count: 61))
        XCTAssertTrue(nameCount.waitForExistence(timeout: 5))
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Standup")
        XCTAssertTrue(nameCount.waitForDisappearance(timeout: 5))
        let instruction = app.textViews["dictation-recipe-instruction"]
        instruction.click()
        instruction.typeText("Write it as a standup note.")
        XCTAssertTrue(renderedText(of: app.staticTexts["dictation-recipe-instruction-count"]).contains("27"))
        XCTAssertFalse(app.staticTexts["dictation-recipe-error"].exists)
        attachScreenshot(named: "pr-settings-recipe-editor")
        app.buttons["dictation-recipe-save"].click()

        let edits = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings-dictation-recipe-edit-'"))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { edits.count == 1 })
        XCTAssertFalse(app.staticTexts["dictation-recipe-error"].exists, "Saving closes the editor")
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'settings-dictation-recipe-delete-'")).firstMatch.exists)
        attachScreenshot(named: "pr-settings-recipes")
        let picker = app.control(withIdentifier: "settings-dictation-text-mode")
        XCTAssertTrue(app.revealInSettings(picker, tab: .text))
        picker.click()
        let bullets = app.menuItems["settings-dictation-text-mode-recipe-builtin.bullets"]
        XCTAssertTrue(bullets.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.menuItems["settings-dictation-text-mode-recipe-builtin.code"].exists)
        XCTAssertEqual(app.menuItems.matching(NSPredicate(
            format: "identifier BEGINSWITH 'settings-dictation-text-mode-recipe-'")).count, 6)
        bullets.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: picker).contains("Bullet list") })
    }

    @MainActor
    func testUnreadableRecipesCanBeReset() throws {
        let app = try XCUIApplication.launchSettings(#""dictationRecipes":"not json""#)
        defer { finishUITestApplication(app) }
        let reset = app.control(withIdentifier: "settings-dictation-recipe-reset")
        XCTAssertTrue(app.revealInSettings(reset, tab: .polish))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-recipes-invalid").exists)
        XCTAssertFalse(app.buttons["settings-dictation-recipe-new"].isEnabled)

        reset.click()

        XCTAssertTrue(reset.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.buttons["settings-dictation-recipe-new"].isEnabled)
    }

    @MainActor
    func testOllamaThatDoesNotAnswerCanBeCheckedAgain() throws {
        let app = try XCUIApplication.launchSettings(#""dictationPolishEngine":"ollama""#)
        defer { finishUITestApplication(app) }
        let missing = app.control(withIdentifier: "settings-dictation-polish-ollama-missing")
        XCTAssertTrue(app.revealInSettings(missing, tab: .polish))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-retry").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-model").exists)
    }

    @MainActor
    func testOllamaWithNoModelsSaysSo() throws {
        let app = try XCUIApplication.launchSettings(#""dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-empty"])
        defer { finishUITestApplication(app) }
        let empty = app.control(withIdentifier: "settings-dictation-polish-ollama-empty")
        XCTAssertTrue(app.revealInSettings(empty, tab: .polish))
        XCTAssertTrue(renderedText(of: empty).contains("ollama pull qwen3:"))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-retry").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-model").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-checking").exists)
    }

    @MainActor
    func testAppleIntelligenceThatCannotRunSaysWhyAndOllamaCanBeChosen() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"appleOnDevice""#, arguments: ["-simulate-no-apple-intelligence"])
        defer { finishUITestApplication(app) }
        let unavailable = app.control(withIdentifier: "settings-dictation-polish-unavailable")
        XCTAssertTrue(app.revealInSettings(unavailable, tab: .polish))
        XCTAssertTrue(renderedText(of: unavailable).contains("Apple Intelligence is turned off"))
        attachScreenshot(named: "pr-settings-polish-apple-unavailable")
        let ollama = app.control(withIdentifier: "settings-dictation-polish-engine-ollama")
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-engine-apple").isSelected)
        XCTAssertTrue(app.revealInSettings(ollama))

        ollama.click()

        XCTAssertTrue(unavailable.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-missing").waitForExistence(timeout: 5))
    }

    @MainActor
    func testAPolishedDictationCanStillBePastedWithoutPolish() throws {
        let app = try launchPolishing()
        defer { finishUITestApplication(app) }
        deliver(app, quietly: true)
        XCTAssertFalse(app.staticTexts["dictation-panel-polish-notice"].exists)
        XCTAssertTrue(app.buttons["menu-bar-paste-unpolished"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.buttons["menu-bar-paste-last"].exists)
    }

    @MainActor
    func testPolishingCanBeSkippedToPasteTheCleanText() throws {
        let app = try launchPolishing("-seed-dictation-polish-held")
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.prepareForInteraction())
        let dictate = app.buttons["menu-bar-dictate"]
        XCTAssertTrue(dictate.waitForStableFrame(timeout: 5))
        dictate.click()
        XCTAssertTrue(app.staticTexts["dictation-panel-transcript"].waitForExistenceFast(timeout: 5))
        dictate.click()
        let skip = app.buttons["dictation-panel-skip-polish"]
        XCTAssertTrue(skip.waitForHittable(timeout: 4))
        XCTAssertTrue(app.staticTexts["dictation-panel-polish-hint"].exists)
        XCTAssertTrue(renderedText(of: app.staticTexts["dictation-panel-state"]).contains("Polishing"))
        attachScreenshot(named: "pr-capsule-polishing")
        skip.click()
        XCTAssertTrue(app.staticTexts["dictation-panel-delivery-status"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.staticTexts["dictation-panel-polish-notice"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["menu-bar-paste-unpolished"].exists)
    }

    @MainActor
    func testARewriteThatChangesTheMeaningPastesCleanAndSaysWhy() throws {
        for verified in [true, false] {
            let app = try launchPolishing(verified: verified, "-seed-dictation-polish-unfaithful")
            defer { finishUITestApplication(app) }
            deliver(app)
            XCTAssertTrue(app.staticTexts["dictation-panel-polish-notice"].waitForExistenceFast(timeout: 5),
                          "The reason must show on the \(verified ? "verified" : "unverified") delivery too")
            XCTAssertFalse(app.buttons["menu-bar-paste-unpolished"].exists)
        }
    }

    @MainActor
    func testARecipeShapesTheDictationAndKeepsItsFacts() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += ["-seed-dictation", "-seed-dictation-delivery", "-seed-dictation-verified",
                                "-seed-dictation-english"]
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationTextMode":"polish","dictationPolishRecipe":"builtin.bullets"}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.prepareForInteraction())
        let dictate = app.buttons["menu-bar-dictate"]
        XCTAssertTrue(dictate.waitForStableFrame(timeout: 5))
        dictate.click()
        let mode = app.control(withIdentifier: "dictation-panel-text-mode")
        XCTAssertTrue(mode.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: mode).contains("Bullet list"))
        XCTAssertTrue(app.staticTexts["dictation-panel-transcript"].waitForExistenceFast(timeout: 5))
        dictate.click()
        XCTAssertTrue(waitForQuietDelivery(app))
        XCTAssertFalse(app.staticTexts["dictation-panel-polish-notice"].exists)
        XCTAssertTrue(app.buttons["menu-bar-paste-unpolished"].waitForExistenceFast(timeout: 5))
    }

    @MainActor
    private func launchPolishing(verified: Bool = true, _ arguments: String...) throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += ["-seed-dictation", "-seed-dictation-delivery", "-seed-dictation-english"]
            + (verified ? ["-seed-dictation-verified"] : []) + arguments
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] =
            #"{"globalDictationEnabled":true,"dictationTextMode":"polish"}"#
        app.launchSecreteo()
        return app
    }

    @MainActor
    private func deliver(_ app: XCUIApplication, quietly: Bool = false) {
        dictateOnce(app)
        if quietly {
            XCTAssertTrue(waitForQuietDelivery(app))
        } else {
            XCTAssertTrue(app.staticTexts["dictation-panel-delivery-status"].waitForExistenceFast(timeout: 5))
        }
    }
}
