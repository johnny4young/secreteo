import XCTest

/// Runs the real app with a temporary store. Input is synthesized globally, so nothing
/// is clicked until this app is in front.
class SecreteoUITestCase: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    @MainActor
    func finishUITestApplication(_ application: XCUIApplication) {
        application.terminate()
    }

    /// Evidence for a PR, so it must show the state it settled on.
    @MainActor
    func attachScreenshot(named name: String) {
        Thread.sleep(forTimeInterval: 1)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

enum UITestLocale {
    static let environmentLocale = "en"
}

extension XCUIApplication {
    @MainActor
    static func secreteo(showMenuBarContent: Bool = false, language: String = "en") throws -> XCUIApplication {
        let application = XCUIApplication()
        application.launchArguments = ["-use-temp-store", "-AppleLanguages", "(\(language))"]
        if language != "en" { application.launchArguments += ["-app-language", language] }
        if showMenuBarContent { application.launchArguments.append("-show-menu-content") }
        return application
    }

    @MainActor
    func launchSecreteo() {
        launch()
        activate()
        XCTAssertTrue(wait(for: .runningForeground, timeout: 30))
    }

    @MainActor
    @discardableResult
    func prepareForInteraction(timeout: TimeInterval = 10) -> Bool {
        activate()
        return wait(for: .runningForeground, timeout: timeout)
    }
}

extension XCUIApplication {
    @MainActor
    func control(withIdentifier identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Settings with dictation on and these extra saved values, as JSON members.
    @MainActor
    static func launchSettings(
        _ defaults: String, arguments: [String] = [], language: String = "en"
    ) throws -> XCUIApplication {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true, language: language)
        app.launchArguments += arguments
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = "{\"globalDictationEnabled\":true,\(defaults)}"
        app.launchSecreteo()
        XCTAssertTrue(app.buttons["menu-settings"].waitForStableFrame(timeout: 30))
        app.buttons["menu-settings"].click()
        XCTAssertTrue(app.control(withIdentifier: "settings-root").waitForExistence(timeout: 5))
        return app
    }

    /// Settings shows one tab at a time, so a control is reached through its tab.
    @MainActor
    func openSettingsTab(_ tab: SettingsTabIdentifier) {
        let button = control(withIdentifier: tab.rawValue)
        XCTAssertTrue(button.waitForStableFrame(timeout: 5), tab.rawValue)
        button.click()
    }

    @MainActor
    func revealInSettings(_ element: XCUIElement, tab: SettingsTabIdentifier) -> Bool {
        openSettingsTab(tab)
        return revealInSettings(element)
    }

    /// A row may be scrolled out of its tab, so it looks down first and then back up.
    /// Scrolling is synthesized globally, so it happens only while this app is in front.
    @MainActor
    func revealInSettings(_ element: XCUIElement) -> Bool {
        guard state == .runningForeground else { return false }
        return scrollSettings(to: element)
    }

    /// Without the foreground check, for the packaged agent app, which may not report itself in front.
    @MainActor
    func scrollSettings(to element: XCUIElement) -> Bool {
        let form = control(withIdentifier: "settings-root")
        // A row still in the tree says which way it is.
        if element.exists, !element.isHittable, element.frame.midY < form.frame.minY {
            for _ in 0..<12 {
                if element.isHittable { break }
                form.scroll(byDeltaX: 0, deltaY: 400)
            }
        }
        for _ in 0..<8 {
            if element.exists && element.isHittable { break }
            form.scroll(byDeltaX: 0, deltaY: -400)
        }
        for _ in 0..<16 {
            if element.exists && element.isHittable { break }
            form.scroll(byDeltaX: 0, deltaY: 400)
        }
        return element.waitForStableFrame(timeout: 5)
    }
}

enum SettingsTabIdentifier: String, CaseIterable {
    case dictation = "settings-tab-dictation"
    case text = "settings-tab-text"
    case polish = "settings-tab-polish"
    case history = "settings-tab-history"
    case general = "settings-tab-general"
}

extension XCUIElement {
    @MainActor
    func waitForHittable(timeout: TimeInterval) -> Bool {
        waitForStableFrame(timeout: timeout)
    }

    @MainActor
    func waitForDisappearance(timeout: TimeInterval) -> Bool {
        waitForUITestCondition(timeout: timeout) { !self.exists }
    }

    @MainActor
    func waitForExistenceFast(timeout: TimeInterval) -> Bool {
        waitForExistence(timeout: timeout)
    }

    @MainActor
    func waitForStableFrame(timeout: TimeInterval) -> Bool {
        waitForExistence(timeout: timeout) && waitForUITestCondition(timeout: timeout) { self.isHittable }
    }
}

@MainActor
func renderedText(of element: XCUIElement) -> String {
    [element.value as? String, element.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
}

/// Starts a dictation from the menu and stops it once the fixture's words are on screen.
@MainActor
func dictateOnce(_ app: XCUIApplication) {
    XCTAssertTrue(app.prepareForInteraction())
    let dictate = app.buttons["menu-bar-dictate"]
    XCTAssertTrue(dictate.waitForStableFrame(timeout: 5))
    dictate.click()
    XCTAssertTrue(app.staticTexts["dictation-panel-transcript"].waitForExistenceFast(timeout: 5))
    dictate.click()
}

/// A delivery with nothing to read closes the panel at once.
@MainActor
func waitForQuietDelivery(_ app: XCUIApplication, timeout: TimeInterval = 5) -> Bool {
    let panel = app.dialogs["dictation-panel"]
    return waitForUITestCondition(timeout: timeout) { !panel.exists }
}

/// Reads every identified element in one tree pass, for UI that closes on its own.
@MainActor
func renderedTexts(in app: XCUIApplication) -> [String: String] {
    var nodes = (try? app.snapshot().children) ?? []
    var texts: [String: String] = [:]
    while let node = nodes.popLast() {
        if !node.identifier.isEmpty {
            texts[node.identifier] = [node.value as? String, node.label].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        nodes.append(contentsOf: node.children)
    }
    return texts
}

@MainActor
func waitForUITestCondition(timeout: TimeInterval, _ condition: @MainActor () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return condition()
}
