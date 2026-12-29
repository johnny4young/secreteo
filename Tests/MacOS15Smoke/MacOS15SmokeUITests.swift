import AppKit
import XCTest

/// Drives the packaged app the way a new user on macOS 15 meets it. A Release build has no temporary
/// store, so `verify-macos-15.sh` is the only caller: it seeds the preferences on a disposable Mac.
@MainActor
final class MacOS15SmokeUITests: SecreteoUITestCase {
    private static let bundleID = "com.johnny4young.secreteo"

    /// Opening the app again is also how a user reaches Settings from Finder.
    private func open() async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["-AppleLanguages", "(en)"]
        return try await NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: "/Applications/Secreteo.app"), configuration: configuration)
    }

    /// `revealInSettings` needs a foreground app, and an agent app may not report itself as one.
    private func click(_ identifier: String, in app: XCUIApplication) {
        let element = app.control(withIdentifier: identifier)
        XCTAssertTrue(element.waitForExistence(timeout: 10), identifier)
        for _ in 0..<12 where !element.isHittable {
            app.control(withIdentifier: "settings-root").scroll(byDeltaX: 0, deltaY: -400)
        }
        XCTAssertTrue(element.waitForStableFrame(timeout: 5), identifier)
        element.click()
    }

    private func assertText(_ identifier: String, contains text: String, in app: XCUIApplication) {
        let element = app.control(withIdentifier: identifier)
        XCTAssertTrue(element.waitForExistence(timeout: 5), identifier)
        XCTAssertTrue(renderedText(of: element).contains(text), renderedText(of: element))
    }

    func testSetupThenSettingsWithoutTheMacOS26Features() async throws {
        _ = try XCTUnwrap(
            ProcessInfo.processInfo.environment["SECRETEO_HOSTED_SMOKE"], "This changes the installed app's settings")
        let app = XCUIApplication(bundleIdentifier: Self.bundleID)
        let launched = try await open()
        defer { launched.terminate() }

        XCTAssertTrue(app.control(withIdentifier: "onboarding-dictation").waitForExistence(timeout: 30))
        attachScreenshot(named: "macos15-onboarding")
        click("onboarding-continue", in: app)
        let modelStep = app.control(withIdentifier: "onboarding-model")
        XCTAssertTrue(modelStep.waitForExistence(timeout: 10))
        click("onboarding-skip", in: app)
        XCTAssertTrue(modelStep.waitForDisappearance(timeout: 10))
        // The app quits within seconds when its menu bar icon cannot show.
        XCTAssertFalse(waitForUITestCondition(timeout: 5) { launched.isTerminated })

        let reopened = try await open()
        XCTAssertEqual(reopened.processIdentifier, launched.processIdentifier)
        click("settings-tab-dictation", in: app)
        let engines = ["parakeet", "ultra"].map { app.control(withIdentifier: "settings-dictation-engine-\($0)") }
        XCTAssertTrue(engines[0].waitForExistence(timeout: 5))
        XCTAssertTrue(engines.contains { $0.isSelected }, "The saved Apple Speech choice falls back")
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-engine-apple").exists)
        attachScreenshot(named: "macos15-settings-dictation")

        click("settings-tab-polish", in: app)
        click("settings-dictation-polish-engine-apple", in: app)
        assertText("settings-dictation-polish-unavailable", contains: "macOS 26 or later is required", in: app)
        click("settings-dictation-translate-en", in: app)
        assertText("settings-dictation-translate-status", contains: "requires macOS 26 or later", in: app)
        XCTAssertFalse(app.control(withIdentifier: "settings-dictation-translate-download").exists)
        attachScreenshot(named: "macos15-settings-polish")
        XCTAssertFalse(launched.isTerminated)
    }
}
