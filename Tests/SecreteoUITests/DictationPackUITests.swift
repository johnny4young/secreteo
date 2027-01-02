import Foundation
import XCTest

final class DictationPackUITests: SecreteoUITestCase {
    @MainActor
    func testExportPackThroughNativeSavePanelSupportsCancelAndMetadata() throws {
        let fixtureRoot = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        let longTerm = String(repeating: "a", count: 65)
        let replacements = #"[{"trigger":"sig","replacement":"Line 1\nLine 2"}]"#
        let recipes = #"[{"id":"custom-1","name":"Brief","instruction":"Keep every fact.\nBe concise."}]"#
        let app = try launchPackSettings(
            defaults: #""customVocabulary":"SwiftUI, \#(longTerm)","dictationReplacements":\#(jsonString(replacements)),"dictationRecipes":\#(jsonString(recipes))"#,
            fixtureRoot: fixtureRoot)
        defer { finishUITestApplication(app) }

        let exportButton = app.buttons["settings-dictation-pack-export"]
        XCTAssertTrue(app.revealInSettings(exportButton, tab: .text))
        exportButton.click()

        let sheet = app.control(withIdentifier: "settings-pack-export-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        let confirm = app.buttons["settings-pack-export-confirm"]
        XCTAssertFalse(confirm.isEnabled, "Nothing starts selected")
        let authorField = app.textFields["settings-pack-export-author"]
        XCTAssertEqual(authorField.value as? String ?? "", "", "Author starts blank")

        let nameField = app.textFields["settings-pack-export-name"]
        nameField.click()
        nameField.typeText("Swift Pack")
        let descriptionField = app.textFields["settings-pack-export-description"]
        descriptionField.click()
        descriptionField.typeText("Offline team terms")
        let languagesField = app.textFields["settings-pack-export-languages"]
        languagesField.click()
        languagesField.typeText("en, es")
        authorField.click()
        authorField.typeText("Johnny")

        XCTAssertTrue(app.control(withIdentifier: "settings-pack-export-unsupported").exists)
        app.checkBoxes["settings-pack-export-vocabulary-toggle"].click()
        app.checkBoxes["settings-pack-export-replacements-toggle"].click()
        app.checkBoxes["settings-pack-export-recipes-toggle"].click()
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-export-vocabulary-count")), "1 of 1")
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-export-replacements-count")), "1 of 1")
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-export-recipes-count")), "1 of 1")
        XCTAssertTrue(app.checkBoxes.matching(identifier: "settings-pack-export-vocabulary-entry").count == 2)
        XCTAssertTrue(app.checkBoxes.matching(identifier: "settings-pack-export-replacements-entry").count == 1)
        XCTAssertTrue(app.checkBoxes.matching(identifier: "settings-pack-export-recipes-entry").count == 1)
        XCTAssertTrue(confirm.isEnabled)
        attachScreenshot(named: "pr-settings-pack-export-en")

        // Cancel NSSavePanel first: sheet must remain open with fields and selections intact.
        confirm.click()
        let savePanel = app.sheets.element(boundBy: 1)
        XCTAssertTrue(savePanel.waitForExistenceFast(timeout: 5))
        savePanel.buttons["Cancel"].click()
        XCTAssertTrue(sheet.exists)
        XCTAssertEqual(nameField.value as? String, "Swift Pack")
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-export-vocabulary-count")), "1 of 1")

        // Oversized metadata fails immediately without opening NSSavePanel.
        nameField.click()
        app.typeKey("a", modifierFlags: .command)
        nameField.typeText(String(repeating: "x", count: 81))
        confirm.click()
        XCTAssertTrue(app.control(withIdentifier: "settings-pack-export-error").waitForExistenceFast(timeout: 5))
        XCTAssertFalse(savePanel.exists)
        XCTAssertTrue(sheet.exists)

        // Valid name saves and closes the sheet cleanly.
        let exportDir = fixtureRoot.appendingPathComponent("dictation-pack-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        nameField.click()
        app.typeKey("a", modifierFlags: .command)
        nameField.typeText("Swift Pack")
        confirm.click()
        XCTAssertTrue(savePanel.waitForExistenceFast(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(sheet.waitForDisappearance(timeout: 5))
        let status = app.control(withIdentifier: "settings-dictation-pack-status")
        XCTAssertTrue(status.waitForExistenceFast(timeout: 5))
        XCTAssertEqual(renderedText(of: status), "Pack exported.")
        XCTAssertFalse(app.buttons["settings-pack-export-cancel"].exists)

        let exportedURL = exportDir.appendingPathComponent("secreteo-pack.json")
        let exportedData = try Data(contentsOf: exportedURL)
        let exportedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: exportedData) as? [String: Any])
        XCTAssertEqual(exportedJSON["format"] as? String, "secreteo-pack/1")
        XCTAssertNil(exportedJSON["version"])
        let exportedMeta = try XCTUnwrap(exportedJSON["metadata"] as? [String: Any])
        XCTAssertEqual(exportedMeta["name"] as? String, "Swift Pack")
        XCTAssertEqual(exportedMeta["author"] as? String, "Johnny")
        XCTAssertEqual(exportedJSON["vocabulary"] as? [String], ["SwiftUI"])
        XCTAssertEqual((exportedJSON["replacements"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((exportedJSON["recipes"] as? [[String: Any]])?.count, 1)
    }

    @MainActor
    func testImportPackPreviewShowsFullContentConflictsAndCancelSafety() throws {
        let fixtureRoot = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        let packDir = fixtureRoot.appendingPathComponent("dictation-pack-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        let packPayload: [String: Any] = [
            "format": "secreteo-pack/1",
            "metadata": [
                "name": "Team Pack",
                "description": "Shared offline dictionary",
                "languages": ["en", "es"],
                "author": "QA"
            ],
            "vocabulary": ["ExistingTerm", "FastAPI", "SwiftUI"],
            "replacements": [
                ["trigger": "sig", "replacement": "First line\nSecond full line"]
            ],
            "recipes": [
                ["id": "conflict-id", "name": "Pack Rule", "instruction": "Should keep mine."],
                ["id": "builtin.formal", "name": "Formal", "instruction": "Skip builtin."],
                ["id": "   ", "name": "Bad", "instruction": "Skip invalid."],
                ["id": "new-recipe", "name": "Status", "instruction": "Keep all facts.\nReturn short bullets."]
            ]
        ]
        try JSONSerialization.data(withJSONObject: packPayload)
            .write(to: packDir.appendingPathComponent("team-pack.json"))

        let storedRecipes = #"[{"id":"conflict-id","name":"My Rule","instruction":"Original"}]"#
        let app = try launchPackSettings(
            defaults: #""customVocabulary":"ExistingTerm","dictationRecipes":\#(jsonString(storedRecipes))"#,
            fixtureRoot: fixtureRoot)
        defer { finishUITestApplication(app) }

        let importButton = app.buttons["settings-dictation-pack-import"]
        XCTAssertTrue(app.revealInSettings(importButton, tab: .text))
        importButton.click()
        let picker = app.sheets.firstMatch
        XCTAssertTrue(picker.waitForExistenceFast(timeout: 5))
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { picker.buttons["OKButton"].isEnabled })
        app.typeKey(.return, modifierFlags: [])

        let sheet = app.control(withIdentifier: "settings-pack-import-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: app.control(withIdentifier: "settings-pack-import-metadata"))
            .contains("Team Pack"))
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-import-vocabulary-count")), "2 of 99")
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-import-replacements-count")), "1 of 500")
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-import-recipes-count")), "1 of 19")

        let replacementBoxes = app.checkBoxes.matching(identifier: "settings-pack-import-replacements-entry")
        XCTAssertEqual(replacementBoxes.count, 1)
        XCTAssertTrue(renderedText(of: replacementBoxes.firstMatch).contains("Second full line"))
        let recipeBoxes = app.checkBoxes.matching(identifier: "settings-pack-import-recipes-entry")
        XCTAssertEqual(recipeBoxes.count, 1)
        XCTAssertTrue(renderedText(of: recipeBoxes.firstMatch).contains("Return short bullets."))
        XCTAssertFalse(renderedText(of: recipeBoxes.firstMatch).contains("new-recipe"))

        let notices = app.staticTexts.matching(identifier: "settings-pack-import-notice")
            .allElementsBoundByIndex.map { renderedText(of: $0) }
        XCTAssertTrue(notices.contains("Already in your library: 1."))
        XCTAssertTrue(notices.contains("Kept yours (same ID): 1."))
        XCTAssertTrue(notices.contains("Built-in recipes skipped: 1."))
        XCTAssertTrue(notices.contains("Invalid recipes skipped: 1."))

        app.checkBoxes["settings-pack-import-vocabulary-toggle"].click()
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-import-vocabulary-count")), "0 of 99")
        app.checkBoxes["settings-pack-import-vocabulary-toggle"].click()
        app.checkBoxes["settings-pack-import-replacements-toggle"].click()
        app.checkBoxes["settings-pack-import-replacements-toggle"].click()
        app.checkBoxes["settings-pack-import-recipes-toggle"].click()
        app.checkBoxes["settings-pack-import-recipes-toggle"].click()
        XCTAssertEqual(app.checkBoxes.matching(identifier: "settings-pack-import-vocabulary-entry").count, 2)
        attachScreenshot(named: "pr-settings-pack-import-en")

        app.buttons["settings-pack-import-cancel"].click()
        XCTAssertTrue(sheet.waitForDisappearance(timeout: 5))
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-pack-status").exists)

        importButton.click()
        XCTAssertTrue(picker.waitForExistenceFast(timeout: 5))
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { picker.buttons["OKButton"].isEnabled })
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        app.buttons["settings-pack-import-confirm"].click()
        XCTAssertTrue(sheet.waitForDisappearance(timeout: 5))
        let status = app.control(withIdentifier: "settings-dictation-pack-status")
        XCTAssertTrue(status.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: status).contains("Imported 4 pack entries."))
    }

    @MainActor
    func testExportPackInSpanishDisablesUnreadableSections() throws {
        let fixtureRoot = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        let app = try launchPackSettings(
            defaults: #""customVocabulary":"Secreteo","dictationReplacements":"broken","dictationRecipes":"broken""#,
            fixtureRoot: fixtureRoot,
            language: "es")
        defer { finishUITestApplication(app) }

        let exportButton = app.buttons["settings-dictation-pack-export"]
        XCTAssertTrue(app.revealInSettings(exportButton, tab: .text))
        exportButton.click()

        let sheet = app.control(withIdentifier: "settings-pack-export-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(app.control(withIdentifier: "settings-pack-export-replacements-unreadable").exists)
        XCTAssertTrue(app.control(withIdentifier: "settings-pack-export-recipes-unreadable").exists)
        attachScreenshot(named: "pr-settings-pack-export-es")
        app.buttons["settings-pack-export-cancel"].click()
        XCTAssertTrue(sheet.waitForDisappearance(timeout: 5))
    }

    @MainActor
    func testImportPackInSpanishShowsLocalizedPreviewAndStatus() throws {
        let fixtureRoot = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }
        let packDir = fixtureRoot.appendingPathComponent("dictation-pack-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        let packPayload: [String: Any] = [
            "format": "secreteo-pack/1",
            "vocabulary": ["Secreteo", "Herdr"],
            "recipes": [
                ["id": "conflict-id", "name": "Otra", "instruction": "Distinta."]
            ]
        ]
        try JSONSerialization.data(withJSONObject: packPayload)
            .write(to: packDir.appendingPathComponent("paquete-es.json"))
        let storedRecipes = #"[{"id":"conflict-id","name":"Mi regla","instruction":"Original"}]"#
        let app = try launchPackSettings(
            defaults: #""customVocabulary":"Secreteo","dictationRecipes":\#(jsonString(storedRecipes))"#,
            fixtureRoot: fixtureRoot,
            language: "es")
        defer { finishUITestApplication(app) }

        let importButton = app.buttons["settings-dictation-pack-import"]
        XCTAssertTrue(app.revealInSettings(importButton, tab: .text))
        importButton.click()
        let picker = app.sheets.firstMatch
        XCTAssertTrue(picker.waitForExistenceFast(timeout: 5))
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(waitForUITestCondition(timeout: 5) { picker.buttons["OKButton"].isEnabled })
        app.typeKey(.return, modifierFlags: [])

        let sheet = app.control(withIdentifier: "settings-pack-import-sheet")
        XCTAssertTrue(sheet.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(sheet.staticTexts["Importar paquete"].exists)
        XCTAssertEqual(renderedText(of: app.control(withIdentifier: "settings-pack-import-vocabulary-count")), "1 de 99")
        let notices = app.staticTexts.matching(identifier: "settings-pack-import-notice")
            .allElementsBoundByIndex.map { renderedText(of: $0) }
        XCTAssertTrue(notices.contains("Ya en tu biblioteca: 1."))
        XCTAssertTrue(notices.contains("Se conservaron las tuyas (mismo ID): 1."))
        attachScreenshot(named: "pr-settings-pack-import-es")

        app.buttons["settings-pack-import-confirm"].click()
        XCTAssertTrue(sheet.waitForDisappearance(timeout: 5))
        let status = app.control(withIdentifier: "settings-dictation-pack-status")
        XCTAssertTrue(status.waitForExistenceFast(timeout: 5))
        XCTAssertTrue(renderedText(of: status).contains("Se importó 1 entrada del paquete."))
    }

    @MainActor
    private func launchPackSettings(
        defaults: String, fixtureRoot: URL, language: String = "en"
    ) throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true, language: language)
        app.launchArguments.append("-seed-dictation-pack-picker")
        app.launchEnvironment["TMPDIR"] = fixtureRoot.path
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true,\#(defaults)}"#
        app.launchSecreteo()
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        app.buttons["menu-settings"].click()
        XCTAssertTrue(app.control(withIdentifier: "settings-root").waitForExistence(timeout: 5))
        return app
    }

    private func makeFixtureDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("secreteo-pack-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func jsonString(_ value: String) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}
