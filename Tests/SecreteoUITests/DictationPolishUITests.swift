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
    func testASavedCloudModelIsFlaggedAndNotOffered() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOllamaModel":"gemma4:cloud""#,
            arguments: ["-seed-ollama-cloud-models"])
        defer { finishUITestApplication(app) }
        let model = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(app.revealInSettings(model, tab: .polish))
        XCTAssertTrue(renderedText(of: model).contains("gemma4:cloud (Cloud)"))
        let warning = app.control(withIdentifier: "settings-dictation-polish-ollama-remote-selected")
        XCTAssertTrue(renderedText(of: warning).contains("Polish only uses models on this Mac."))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-cloud-hidden").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-remote-selected")

        model.click()
        let qwen = app.menuItems["qwen3:8b"]
        XCTAssertTrue(qwen.waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.menuItems["gemma4:cloud"].exists)
        qwen.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: model).contains("qwen3:8b") })
        XCTAssertFalse(warning.exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-cloud-hidden").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-cloud-hidden")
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
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-open").exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-retry").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-model").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-stopped")
    }

    @MainActor
    func testOllamaNotInstalledOffersDownloadAndHomebrewCommand() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-not-installed"])
        defer { finishUITestApplication(app) }
        let notice = app.control(withIdentifier: "settings-dictation-polish-ollama-not-installed")
        XCTAssertTrue(app.revealInSettings(notice, tab: .polish))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-download").exists)
        let copyBrew = app.control(withIdentifier: "settings-dictation-polish-ollama-copy-brew")
        XCTAssertTrue(copyBrew.exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-retry").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-not-installed")
        copyBrew.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: copyBrew).contains("Copied") })
    }

    @MainActor
    func testOllamaWithNoModelsSaysSoAndCanInstallARecommendedModel() throws {
        let app = try XCUIApplication.launchSettings(#""dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-empty"])
        defer { finishUITestApplication(app) }
        let empty = app.control(withIdentifier: "settings-dictation-polish-ollama-empty")
        XCTAssertTrue(app.revealInSettings(empty, tab: .polish))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-recommended-header").exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-rec-copy-0").exists)
        let install = app.control(withIdentifier: "settings-dictation-polish-ollama-rec-install-0")
        XCTAssertTrue(install.exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-retry").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-model").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-checking").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-empty")

        install.click()
        let picker = app.control(withIdentifier: "settings-dictation-polish-ollama-model")
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(of: picker).contains("qwen3.5:"))
        XCTAssertTrue(app.control(withIdentifier: recRow(0)).exists)
        XCTAssertTrue(app.control(withIdentifier: recSelected(0)).exists)
        XCTAssertFalse(app.control(withIdentifier: recUse(0)).exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-pull-progress").exists)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-pull-failed").exists)

        let secondInstall = app.control(withIdentifier: recInstall(1))
        XCTAssertTrue(secondInstall.exists)
        secondInstall.click()
        XCTAssertTrue(app.control(withIdentifier: recSelected(1)).waitForExistence(timeout: 5))
        let firstUse = app.control(withIdentifier: recUse(0))
        XCTAssertTrue(firstUse.waitForExistence(timeout: 5))
        firstUse.click()
        XCTAssertTrue(app.control(withIdentifier: recSelected(0)).waitForExistence(timeout: 5))
    }

    @MainActor
    func testAnOllamaInstallCanBeCancelled() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-empty", "-seed-ollama-pull-held"])
        defer { finishUITestApplication(app) }
        let install = app.control(withIdentifier: recInstall(0))
        XCTAssertTrue(app.revealInSettings(install, tab: .polish))
        install.click()
        let cancel = app.control(withIdentifier: "settings-dictation-polish-ollama-pull-cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-pull-progress").exists)
        attachScreenshot(named: "pr-settings-polish-ollama-pulling")
        cancel.click()
        XCTAssertTrue(install.waitForExistence(timeout: 5))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-pull-failed").exists)
    }

    @MainActor
    func testOllamaWithOnlyEmbeddingModelsHidesPickerAndShowsRecommendations() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-embeddings-only", "-seed-ollama-pull-fails"])
        defer { finishUITestApplication(app) }
        let empty = app.control(withIdentifier: "settings-dictation-polish-ollama-empty")
        XCTAssertTrue(app.revealInSettings(empty, tab: .polish))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-polish-ollama-model").exists)
        XCTAssertTrue(app.control(withIdentifier: recCopy(0)).exists)
        let install = app.control(withIdentifier: recInstall(0))
        XCTAssertTrue(install.exists)
        install.click()
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-pull-failed").waitForExistence(timeout: 5))
    }

    @MainActor
    func testAppleIntelligenceThatCannotRunSaysWhyAndOllamaCanBeChosen() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"appleOnDevice""#, arguments: ["-simulate-no-apple-intelligence"])
        defer { finishUITestApplication(app) }
        let unavailable = app.control(withIdentifier: "settings-dictation-polish-unavailable")
        XCTAssertTrue(app.revealInSettings(unavailable, tab: .polish))
        XCTAssertTrue(renderedText(of: unavailable).contains("Apple Intelligence is turned off"))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-apple-settings").exists)
        let retry = app.control(withIdentifier: "settings-dictation-polish-apple-retry")
        XCTAssertTrue(retry.exists)
        attachScreenshot(named: "pr-settings-polish-apple-unavailable")
        retry.click()
        XCTAssertTrue(unavailable.exists)
        let ollama = app.control(withIdentifier: "settings-dictation-polish-engine-ollama")
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-engine-apple").isSelected)
        XCTAssertTrue(app.revealInSettings(ollama))

        ollama.click()

        XCTAssertTrue(unavailable.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-dictation-polish-ollama-missing").waitForExistence(timeout: 5))
    }

    @MainActor
    func testAnotherServerIsAcceptedOnceBeforeItIsUsed() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama""#, arguments: ["-seed-ollama-models", "-seed-local-server-models"])
        defer { finishUITestApplication(app) }
        let serverMenu = app.control(withIdentifier: "settings-dictation-polish-local-server")
        XCTAssertTrue(app.revealInSettings(serverMenu, tab: .polish))
        let accept = app.control(withIdentifier: "settings-dictation-polish-server-accept")
        let decline = app.control(withIdentifier: "settings-dictation-polish-server-decline")
        let modelMenu = app.control(withIdentifier: "settings-dictation-polish-local-model")

        serverMenu.click()
        app.menuItems["LM Studio"].click()
        XCTAssertTrue(accept.waitForStableFrame(timeout: 5))
        attachScreenshot(named: "pr-settings-polish-server-acceptance")
        decline.click()
        XCTAssertTrue(accept.waitForDisappearance(timeout: 5))
        XCTAssertTrue(renderedText(of: serverMenu).contains("Ollama"))
        XCTAssertFalse(modelMenu.exists)

        serverMenu.click()
        app.menuItems["LM Studio"].click()
        XCTAssertTrue(accept.waitForStableFrame(timeout: 5))
        accept.click()
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText(of: serverMenu).contains("LM Studio"))

        serverMenu.click()
        app.menuItems["llama-server / mlx_lm"].click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: serverMenu).contains("llama-server") })
        XCTAssertFalse(accept.exists)
    }

    @MainActor
    func testLocalOpenAIServerPresetsAndModelSelection() throws {
        let app = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOtherServersAccepted":true,"dictationPolishLocalServerPreset":"lmStudio""#,
            arguments: ["-seed-local-server-models"])
        defer { finishUITestApplication(app) }
        let serverMenu = app.control(withIdentifier: "settings-dictation-polish-local-server")
        XCTAssertTrue(app.revealInSettings(serverMenu, tab: .polish))
        XCTAssertTrue(renderedText(of: serverMenu).contains("LM Studio"))

        let modelMenu = app.control(withIdentifier: "settings-dictation-polish-local-model")
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 5))
        modelMenu.click()
        let qwen = app.menuItems["qwen2.5-7b-instruct"]
        XCTAssertTrue(qwen.waitForExistenceFast(timeout: 5))
        qwen.click()
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: modelMenu).contains("qwen2.5-7b-instruct")
        })
        attachScreenshot(named: "pr-settings-polish-local-server-lmstudio")

        serverMenu.click()
        let customItem = app.menuItems["Custom"]
        XCTAssertTrue(customItem.waitForExistenceFast(timeout: 5))
        customItem.click()
        let urlField = app.textFields["settings-dictation-polish-custom-url"]
        XCTAssertTrue(urlField.waitForHittable(timeout: 5))
        try requireForeground(app)
        urlField.click()
        urlField.typeText("https://api.example.com/v1\r")
        let errorText = app.control(withIdentifier: "settings-dictation-polish-custom-url-error")
        XCTAssertTrue(errorText.waitForExistence(timeout: 5))
        XCTAssertFalse(modelMenu.exists)
        attachScreenshot(named: "pr-settings-polish-local-server-custom-error")

        urlField.click()
        urlField.typeKey("a", modifierFlags: .command)
        urlField.typeText("http://127.0.0.1:9000/v1\r")
        XCTAssertTrue(errorText.waitForDisappearance(timeout: 5))
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 5))
        attachScreenshot(named: "pr-settings-polish-local-server-custom-valid")

        urlField.click()
        urlField.typeKey("a", modifierFlags: .command)
        urlField.typeText("http://127.0.0.1:9100/v1")
        XCTAssertTrue(modelMenu.waitForDisappearance(timeout: 5))
        serverMenu.click()
        app.menuItems["LM Studio"].click()
        XCTAssertTrue(urlField.waitForDisappearance(timeout: 5))
        serverMenu.click()
        customItem.click()
        XCTAssertTrue(urlField.waitForHittable(timeout: 5))
        XCTAssertEqual(urlField.value as? String, "http://127.0.0.1:9100/v1")

        // An unfinished edit does not erase the saved URL.
        urlField.click()
        urlField.typeKey("a", modifierFlags: .command)
        urlField.typeText("http://127.0.0.")
        XCTAssertTrue(modelMenu.waitForDisappearance(timeout: 5))
        app.openSettingsTab(.general)
        XCTAssertTrue(urlField.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.revealInSettings(urlField, tab: .polish))
        XCTAssertEqual(urlField.value as? String, "http://127.0.0.1:9100/v1")
        XCTAssertTrue(modelMenu.waitForExistence(timeout: 5))
        XCTAssertFalse(errorText.exists)

        urlField.click()
        urlField.typeKey("a", modifierFlags: .command)
        urlField.typeKey(.delete, modifierFlags: [])
        urlField.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(modelMenu.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testLocalOpenAIServerStates() throws {
        let missingApp = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOtherServersAccepted":true,"dictationPolishLocalServerPreset":"lmStudio""#)
        defer { finishUITestApplication(missingApp) }
        let missing = missingApp.control(withIdentifier: "settings-dictation-polish-local-missing")
        XCTAssertTrue(missingApp.revealInSettings(missing, tab: .polish))
        XCTAssertTrue(missingApp.control(withIdentifier: "settings-dictation-polish-local-retry").exists)

        let unusableApp = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOtherServersAccepted":true,"dictationPolishLocalServerPreset":"llamaOrMLX""#,
            arguments: ["-seed-local-server-unusable-models"])
        defer { finishUITestApplication(unusableApp) }
        let empty = unusableApp.control(withIdentifier: "settings-dictation-polish-local-empty")
        XCTAssertTrue(unusableApp.revealInSettings(empty, tab: .polish))
        XCTAssertFalse(unusableApp.control(withIdentifier: "settings-dictation-polish-local-model").exists)
        XCTAssertTrue(unusableApp.control(withIdentifier: "settings-dictation-polish-local-cloud-hidden").exists)
        XCTAssertTrue(unusableApp.control(withIdentifier: "settings-dictation-polish-local-retry").exists)

        let cloudApp = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOtherServersAccepted":true,"dictationPolishLocalServerPreset":"lmStudio","dictationPolishLocalServerModel.lmStudio":"gemma4:cloud""#,
            arguments: ["-seed-local-server-cloud-models"])
        defer { finishUITestApplication(cloudApp) }
        let remoteWarning = cloudApp.control(withIdentifier: "settings-dictation-polish-local-remote-selected")
        XCTAssertTrue(cloudApp.revealInSettings(remoteWarning, tab: .polish))
        let cloudModel = cloudApp.control(withIdentifier: "settings-dictation-polish-local-model")
        XCTAssertTrue(renderedText(of: cloudModel).contains("gemma4:cloud (Cloud)"))
        XCTAssertTrue(cloudApp.control(withIdentifier: "settings-dictation-polish-local-cloud-hidden").exists)

        let checkingApp = try XCUIApplication.launchSettings(
            #""dictationPolishEngine":"ollama","dictationPolishOtherServersAccepted":true,"dictationPolishLocalServerPreset":"lmStudio""#,
            arguments: ["-seed-local-server-checking"])
        defer { finishUITestApplication(checkingApp) }
        let checking = checkingApp.control(withIdentifier: "settings-dictation-polish-local-checking")
        XCTAssertTrue(checkingApp.revealInSettings(checking, tab: .polish))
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
    func testAPartlyPolishedDictationSaysSo() throws {
        for (language, words) in [
            ("en", "Only part of the text was polished."), ("es", "Solo se pulió una parte del texto.")
        ] {
            let app = try launchPolishing(language: language, "-seed-dictation-polish-partial")
            defer { finishUITestApplication(app) }
            deliver(app)
            let notice = app.staticTexts["dictation-panel-polish-notice"]
            XCTAssertTrue(notice.waitForExistenceFast(timeout: 5))
            XCTAssertTrue(renderedText(of: notice).contains(words))
            attachScreenshot(named: "pr-capsule-polish-partial-\(language)")
            XCTAssertTrue(app.buttons["menu-bar-paste-unpolished"].waitForExistenceFast(timeout: 5))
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
    private func launchPolishing(
        verified: Bool = true, language: String = "en", _ arguments: String...
    ) throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true, language: language)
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

    /// Synthesized input is global, so it must never reach another app.
    @MainActor
    private func requireForeground(_ app: XCUIApplication) throws {
        guard app.state == .runningForeground else { throw XCTSkip("The app is not in front") }
    }

    private func recRow(_ index: Int) -> String { "settings-dictation-polish-ollama-rec-\(index)" }
    private func recSelected(_ index: Int) -> String { "settings-dictation-polish-ollama-rec-selected-\(index)" }
    private func recUse(_ index: Int) -> String { "settings-dictation-polish-ollama-rec-use-\(index)" }
    private func recCopy(_ index: Int) -> String { "settings-dictation-polish-ollama-rec-copy-\(index)" }
    private func recInstall(_ index: Int) -> String { "settings-dictation-polish-ollama-rec-install-\(index)" }
}
