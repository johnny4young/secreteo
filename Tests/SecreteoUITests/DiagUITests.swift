import XCTest

@MainActor
final class DiagUITests: SecreteoUITestCase {
    private enum Step { case click, hoverThenClick, longPress }

    func testAblation() throws {
        var lines: [String] = []
        let cases: [(String, [String], Bool, Step)] = [
            ("plain", ["-diag-plain"], true, .click),
            ("full", [], true, .click),
            ("light", [], false, .click),
            ("nohover", ["-diag-nohover"], true, .click),
            ("noscale", ["-diag-noscale"], true, .click),
            ("noanim", ["-diag-noanim"], true, .click),
            ("nooverlay", ["-diag-nooverlay"], true, .click),
            ("hoverfirst", [], true, .hoverThenClick),
            ("longpress", [], true, .longPress),
        ]
        for round in 1...2 {
            for (name, flags, dark, step) in cases {
                lines.append("\(round) \(name): " + (try probe(flags: flags, dark: dark, step: step)))
            }
        }
        XCTFail(lines.joined(separator: " || "))
    }

    private func probe(flags: [String], dark: Bool, step: Step) throws -> String {
        let app = try XCUIApplication.secreteo(showMenuBarContent: true)
        app.launchArguments += ["-seed-dictation-no-owner"] + flags + (dark ? ["-AppleInterfaceStyle", "Dark"] : [])
        app.launchEnvironment["SECRETEO_UI_TEST_DEFAULTS"] = #"{"globalDictationEnabled":true}"#
        app.launchSecreteo()
        defer { finishUITestApplication(app) }
        let take = app.buttons["menu-bar-take-ownership"]
        guard take.waitForStableFrame(timeout: 20) else { return "never hittable" }
        let window = app.windows.firstMatch.frame
        let before = take.frame
        Thread.sleep(forTimeInterval: 1)
        let settled = take.frame
        switch step {
        case .click: take.click()
        case .hoverThenClick:
            take.hover()
            Thread.sleep(forTimeInterval: 0.5)
            take.click()
        case .longPress: take.press(forDuration: 0.5)
        }
        let taken = app.buttons["menu-bar-dictate"].waitForExistence(timeout: 4)
        if taken { return "ok at \(settled)" }
        let after = "\(take.exists ? (take.value as? String ?? "no value") : "gone") frame \(before) -> \(settled) window \(window) state \(app.state.rawValue)"
        if take.exists { take.click() }
        let second = app.buttons["menu-bar-dictate"].waitForExistence(timeout: 4)
        return "FAIL \(after); second click \(second)"
    }
}
