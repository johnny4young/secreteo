import XCTest

/// The fixture supplies a fixed selection and receiver; no Accessibility, clipboard or engine.
final class SelectionRewriteUITests: SecreteoUITestCase {
    @MainActor
    func testRewriteSelectionPreviewsBeforeReplacing() throws {
        let app = try launchRewrite()
        defer { finishUITestApplication(app) }
        openRewrite(app)
        XCTAssertTrue(app.staticTexts["rewrite-original"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.staticTexts["rewrite-notice"].exists)
        XCTAssertFalse(app.staticTexts["rewrite-instruction"].exists)
        XCTAssertTrue(renderedText(of: app.staticTexts["rewrite-target"]).contains("Rewrite test receiver"))
        XCTAssertTrue(app.buttons["rewrite-say-how"].exists)
        XCTAssertFalse(app.buttons["rewrite-replace"].exists, "Nothing can be replaced before a preview")
        XCTAssertFalse(app.control(withIdentifier: "rewrite-recipes").exists, "The built-in recipes fit as chips")
        attachScreenshot(named: "pr-rewrite-card")
        app.buttons["rewrite-choice-polish"].click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).contains("Don't delete these notes!"))
        attachScreenshot(named: "pr-rewrite-preview")
        app.buttons["rewrite-choose-again"].click()
        XCTAssertTrue(app.buttons["rewrite-choice-polish"].waitForHittable(timeout: 5))
        XCTAssertFalse(preview.exists, "Nothing is replaced while choosing again")
        app.buttons["rewrite-choice-polish"].click()
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        app.buttons["rewrite-replace"].click()
        let state = app.staticTexts["rewrite-state"]
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: state).contains("Rewrite test receiver") })
        XCTAssertFalse(app.buttons["rewrite-replace"].exists)
    }

    @MainActor
    func testARecipeRewriteIsNeverPastedOverAChangedSelection() throws {
        let app = try launchRewrite("-seed-rewrite-selection-changes")
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let bullets = app.buttons["rewrite-choice-builtin.bullets"]
        XCTAssertTrue(bullets.waitForHittable(timeout: 5))
        bullets.click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).hasPrefix("- "))
        app.buttons["rewrite-replace"].click()
        XCTAssertTrue(app.buttons["rewrite-copy"].waitForExistenceFast(timeout: 5))
        XCTAssertFalse(app.buttons["rewrite-replace"].exists)
    }

    @MainActor
    func testTheLastChosenRecipeIsTheSelectedChip() throws {
        let app = try launchRewrite()
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let polish = app.buttons["rewrite-choice-polish"]
        let formal = app.buttons["rewrite-choice-builtin.formal"]
        XCTAssertTrue(formal.waitForHittable(timeout: 5))
        XCTAssertTrue(polish.isSelected, "Polish is the choice until another is made")
        XCTAssertFalse(formal.isSelected)
        XCTAssertEqual(app.buttons["rewrite-choice-builtin.bullets"].label, "Bullet list")
        formal.click()
        XCTAssertTrue(app.staticTexts["rewrite-preview"].waitForExistenceFast(timeout: 5))
        app.buttons["rewrite-choose-again"].click()
        XCTAssertTrue(formal.waitForHittable(timeout: 5))
        XCTAssertTrue(formal.isSelected)
        XCTAssertFalse(polish.isSelected)
    }

    @MainActor
    func testRecipesThatDoNotFitAsChipsStayReachable() throws {
        let recipes = (1...3).map {
            #"{\"id\":\"custom.\#($0)\",\"name\":\"Weekly status update \#($0)\",\"instruction\":\"Short lines.\"}"#
        }
        let app = try launchRewrite(defaults: #","dictationRecipes":"[\#(recipes.joined(separator: ","))]""#)
        defer { finishUITestApplication(app) }
        openRewrite(app)
        XCTAssertTrue(app.buttons["rewrite-choice-builtin.formal"].waitForHittable(timeout: 5))
        let more = app.control(withIdentifier: "rewrite-recipes")
        XCTAssertTrue(more.waitForHittable(timeout: 5))
        attachScreenshot(named: "pr-rewrite-card-more-recipes")
        more.click()
        let last = app.menuItems["rewrite-choice-custom.3"]
        XCTAssertTrue(last.waitForExistenceFast(timeout: 5))
        last.click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).hasPrefix("- "))
        app.buttons["rewrite-choose-again"].click()
        XCTAssertTrue(more.waitForHittable(timeout: 5))
        XCTAssertTrue(more.isSelected, "The chosen recipe is behind More")
        XCTAssertFalse(app.buttons["rewrite-choice-polish"].isSelected)
    }

    @MainActor
    func testRewritingWithoutASelectionExplainsWhatToDo() throws {
        let app = try launchRewrite("-seed-rewrite-nothing-selected")
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let state = app.staticTexts["rewrite-state"]
        XCTAssertTrue(state.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: state).contains("Select some text") })
        XCTAssertFalse(app.buttons["rewrite-choice-polish"].exists)
        app.buttons["rewrite-cancel"].click()
        XCTAssertTrue(state.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testDoubtfulWholeLineCopyAsksBeforeOfferingRecipesAndOffersCopyOnly() throws {
        let app = try launchRewrite("-seed-rewrite-whole-line")
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let state = app.staticTexts["rewrite-state"]
        XCTAssertTrue(state.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(waitForUITestCondition(timeout: 5) {
            renderedText(of: state).contains("Rewrite the whole line?")
        })
        XCTAssertTrue(app.staticTexts["rewrite-original"].exists)
        XCTAssertFalse(app.buttons["rewrite-choice-polish"].exists)
        let confirm = app.buttons["rewrite-confirm-line"]
        XCTAssertTrue(confirm.waitForHittable(timeout: 5))
        attachScreenshot(named: "pr-rewrite-confirm-whole-line")
        confirm.click()
        let polish = app.buttons["rewrite-choice-polish"]
        XCTAssertTrue(polish.waitForHittable(timeout: 5))
        polish.click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).contains("Don't delete these notes!"))
        XCTAssertFalse(app.buttons["rewrite-replace"].exists)
        XCTAssertTrue(app.buttons["rewrite-copy"].waitForHittable(timeout: 5))
        attachScreenshot(named: "pr-rewrite-copy-only-preview")
    }

    @MainActor
    private func launchRewrite(_ arguments: String..., defaults: String = "") throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += arguments
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true\#(defaults)}"#
        app.launchSecreteo()
        return app
    }

    @MainActor
    private func openRewrite(_ app: XCUIApplication) {
        XCTAssertTrue(app.prepareForInteraction())
        let rewrite = app.buttons["menu-bar-rewrite-selection"]
        XCTAssertTrue(rewrite.waitForStableFrame(timeout: 5))
        rewrite.click()
    }
}

extension SelectionRewriteUITests {
    @MainActor
    func testSayingHowRewritesTheSelectionWithTheSpokenInstruction() throws {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        // The delivery fixture's clock keeps Done from landing inside the 0.75 s minimum capture.
        app.launchArguments += ["-seed-dictation", "-seed-dictation-english", "-seed-dictation-delivery",
                                "-seed-dictation-verified"]
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        XCTAssertTrue(app.prepareForInteraction())
        let rewrite = app.buttons["menu-bar-rewrite-selection"]
        XCTAssertTrue(rewrite.waitForStableFrame(timeout: 5))
        rewrite.click()
        let sayHow = app.buttons["rewrite-say-how"]
        XCTAssertTrue(sayHow.waitForHittable(timeout: 5))
        sayHow.click()
        XCTAssertTrue(app.staticTexts["dictation-panel-transcript"].waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.staticTexts["rewrite-live-instruction"].waitForExistenceFast(timeout: 5))
        let card = app.dialogs["rewrite-panel"]
        let capsule = app.dialogs["dictation-panel"]
        XCTAssertTrue(
            waitForUITestCondition(timeout: 5) { card.frame.maxY <= capsule.frame.minY },
            "The card sits above the capsule: \(card.frame) over \(capsule.frame)")
        XCTAssertFalse(card.frame.intersects(capsule.frame))
        let done = app.buttons["rewrite-say-how-done"]
        XCTAssertTrue(done.waitForHittable(timeout: 5))
        done.click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).hasPrefix("- "))
        XCTAssertTrue(app.buttons["rewrite-replace"].exists)
        XCTAssertFalse(app.buttons["menu-bar-paste-last"].exists, "An instruction is not a dictation to paste again")
        app.buttons["rewrite-choose-again"].click()
        XCTAssertTrue(app.staticTexts["rewrite-instruction"].waitForExistenceFast(timeout: 5), "What was said stays shown")
    }

    @MainActor
    func testTranslatingTheSelectionPreviewsAndReplaces() throws {
        let app = try launchRewrite()
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let translate = app.buttons["rewrite-translate"]
        XCTAssertTrue(translate.waitForHittable(timeout: 5))
        XCTAssertEqual(translate.label, "Translate to Spanish")
        translate.click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).contains("No borres estas notas."))
        attachScreenshot(named: "pr-rewrite-translate-preview")
        app.buttons["rewrite-replace"].click()
        let state = app.staticTexts["rewrite-state"]
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { renderedText(of: state).contains("Rewrite test receiver") })
        XCTAssertFalse(app.buttons["rewrite-replace"].exists)
    }

    @MainActor
    func testTranslatingASpanishSelectionOffersEnglish() throws {
        let app = try launchRewrite("-seed-rewrite-spanish")
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let translate = app.buttons["rewrite-translate"]
        XCTAssertTrue(translate.waitForHittable(timeout: 5))
        XCTAssertEqual(translate.label, "Translate to English")
        translate.click()
        let preview = app.staticTexts["rewrite-preview"]
        XCTAssertTrue(preview.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: preview).contains("Don't delete these notes."))
    }

    @MainActor
    func testMissingTranslationLanguagesShowANoticeInRewrite() throws {
        let app = try launchRewrite("-seed-dictation-translate-missing")
        defer { finishUITestApplication(app) }
        openRewrite(app)
        let translate = app.buttons["rewrite-translate"]
        XCTAssertTrue(translate.waitForHittable(timeout: 5))
        translate.click()
        let notice = app.staticTexts["rewrite-notice"]
        XCTAssertTrue(notice.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: notice).contains("System Settings"))
        attachScreenshot(named: "pr-rewrite-translate-missing")
    }

    @MainActor
    func testTranslationActionIsHiddenBeforeMacOS26() throws {
        let app = try launchRewrite("-simulate-macos-before-26")
        defer { finishUITestApplication(app) }
        openRewrite(app)
        XCTAssertTrue(app.buttons["rewrite-say-how"].waitForHittable(timeout: 5))
        XCTAssertFalse(app.buttons["rewrite-translate"].exists)
    }
}
