import AppKit
import Darwin
import Foundation
import XCTest

private enum SmokeError: Error, CustomStringConvertible {
    case unsafeEnvironment(String)
    case commandFailed(String)
    case unexpectedState(String)

    var description: String {
        switch self {
        case .unsafeEnvironment(let detail):
            return "Refusing to run macOS 15 smoke test: \(detail)"
        case .commandFailed(let detail):
            return "Command failed: \(detail)"
        case .unexpectedState(let detail):
            return "Unexpected macOS 15 smoke state: \(detail)"
        }
    }
}

final class MacOS15SmokeUITests: XCTestCase {
    private static let bundleID = "com.johnny4young.secreteo"
    private static let appPath = "/Applications/Secreteo.app"
    private static let executablePath = "/Applications/Secreteo.app/Contents/MacOS/Secreteo"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try ensureHostedSmokeEnvironment()
    }

    @MainActor
    func testFirstLaunchOpensOnboardingAndMenuBarAppStaysAlive() throws {
        try terminateSecreteo()
        defer { try? terminateSecreteo() }
        try resetSecreteoState()

        let pid = try launchSecreteoOnce()
        let app = XCUIApplication(bundleIdentifier: Self.bundleID)

        let onboarding = control(in: app, identifier: "onboarding-dictation")
        XCTAssertTrue(onboarding.waitForExistence(timeout: 30), "Onboarding step 1 did not appear")
        assertSameProcessAlive(pid, app: app, context: "onboarding step 1")

        let progress = control(in: app, identifier: "onboarding-progress")
        let continueButton = control(in: app, identifier: "onboarding-continue")
        let skipButton = control(in: app, identifier: "onboarding-skip")
        XCTAssertTrue(progress.waitForExistence(timeout: 5), "onboarding-progress missing")
        XCTAssertTrue(continueButton.waitForExistence(timeout: 5), "onboarding-continue missing")
        XCTAssertTrue(skipButton.waitForExistence(timeout: 5), "onboarding-skip missing")
        XCTAssertTrue(waitUntil(timeout: 5) { continueButton.isHittable }, "onboarding-continue not hittable")
        attachScreenshot(named: "macos15-onboarding-step1")

        continueButton.click()

        let modelStep = control(in: app, identifier: "onboarding-model")
        XCTAssertTrue(modelStep.waitForExistence(timeout: 10), "Onboarding step 2 did not appear")
        XCTAssertTrue(control(in: app, identifier: "onboarding-model-prepare").waitForExistence(timeout: 5))
        XCTAssertTrue(control(in: app, identifier: "onboarding-model-speech-status").waitForExistence(timeout: 5))
        XCTAssertTrue(control(in: app, identifier: "onboarding-model-detector-status").waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil(timeout: 5) { skipButton.isHittable }, "onboarding-skip not hittable")
        attachScreenshot(named: "macos15-onboarding-step2")

        skipButton.click()
        XCTAssertTrue(waitUntil(timeout: 10) { !modelStep.exists }, "Onboarding did not close after Skip")

        // Past AffordanceWatchdog's 2.25 s check so a premature menu-bar exit is caught.
        spinRunLoop(for: 5)
        assertSameProcessAlive(pid, app: app, context: "after onboarding skip")
    }

    @MainActor
    func testSettingsShowsMacOS26FeaturesUnavailableOnMacOS15() throws {
        try terminateSecreteo()
        defer { try? terminateSecreteo() }
        try resetSecreteoState()

        try writeAndVerifyDefault(key: "hasCompletedOnboarding", flag: "-bool", value: "true", expectedRead: "1")
        try writeAndVerifyDefault(key: "globalDictationEnabled", flag: "-bool", value: "true", expectedRead: "1")
        try writeAndVerifyDefault(
            key: "dictationLiveSpeechEngine", flag: "-string", value: "appleSpeech", expectedRead: "appleSpeech"
        )

        let pid = try launchSecreteoOnce()
        let app = XCUIApplication(bundleIdentifier: Self.bundleID)

        spinRunLoop(for: 2)
        let settingsRoot = control(in: app, identifier: "settings-root")
        for _ in 0..<10 {
            try reopenSecreteo(expectedPID: pid, app: app)
            if settingsRoot.waitForExistence(timeout: 2) { break }
            spinRunLoop(for: 1)
        }
        XCTAssertTrue(settingsRoot.exists, "Settings window did not open on reopen")
        assertSameProcessAlive(pid, app: app, context: "settings opened")

        let dictationTab = control(in: app, identifier: "settings-tab-dictation")
        let polishTab = control(in: app, identifier: "settings-tab-polish")
        XCTAssertTrue(dictationTab.waitForExistence(timeout: 5), "settings-tab-dictation missing")
        XCTAssertTrue(polishTab.waitForExistence(timeout: 5), "settings-tab-polish missing")

        let parakeet = control(in: app, identifier: "settings-dictation-engine-parakeet")
        let ultra = control(in: app, identifier: "settings-dictation-engine-ultra")
        XCTAssertTrue(reveal(parakeet, in: settingsRoot, expectedPID: pid, app: app), "Parakeet engine control not hittable")
        XCTAssertTrue(control(in: app, identifier: "settings-dictation-engine").exists)
        XCTAssertTrue(parakeet.exists)
        XCTAssertTrue(ultra.exists)
        XCTAssertTrue(parakeet.isSelected || ultra.isSelected, "Stored appleSpeech preference did not fall back")
        XCTAssertFalse(control(in: app, identifier: "settings-dictation-engine-apple").exists)
        XCTAssertFalse(control(in: app, identifier: "settings-dictation-apple-speech-vocabulary").exists)
        attachScreenshot(named: "macos15-settings-dictation")

        XCTAssertTrue(reveal(polishTab, in: settingsRoot, expectedPID: pid, app: app), "Polish tab not hittable")
        polishTab.click()
        XCTAssertTrue(control(in: app, identifier: "settings-dictation-polish-engine").waitForExistence(timeout: 10))

        let ollama = control(in: app, identifier: "settings-dictation-polish-engine-ollama")
        let applePolish = control(in: app, identifier: "settings-dictation-polish-engine-apple")
        XCTAssertTrue(ollama.isSelected, "Ollama should be selected by default on macOS 15")
        XCTAssertTrue(reveal(applePolish, in: settingsRoot, expectedPID: pid, app: app), "Apple polish option not hittable")
        applePolish.click()

        let polishUnavailable = control(in: app, identifier: "settings-dictation-polish-unavailable")
        XCTAssertTrue(polishUnavailable.waitForExistence(timeout: 5), "Polish unavailable notice did not appear")
        XCTAssertTrue(
            renderedText(of: polishUnavailable).contains("macOS 26 or later is required"),
            "Unexpected polish unavailable text: \(renderedText(of: polishUnavailable))"
        )

        let translateEnglish = control(in: app, identifier: "settings-dictation-translate-en")
        XCTAssertTrue(
            reveal(translateEnglish, in: settingsRoot, expectedPID: pid, app: app),
            "Translate English option not hittable"
        )
        translateEnglish.click()

        let translateStatus = control(in: app, identifier: "settings-dictation-translate-status")
        XCTAssertTrue(translateStatus.waitForExistence(timeout: 5), "Translation unavailable status did not appear")
        XCTAssertTrue(
            renderedText(of: translateStatus).contains("On-device translation requires macOS 26 or later."),
            "Unexpected translation status text: \(renderedText(of: translateStatus))"
        )
        XCTAssertFalse(control(in: app, identifier: "settings-dictation-translate-download").exists)
        attachScreenshot(named: "macos15-settings-polish")
        assertSameProcessAlive(pid, app: app, context: "settings assertions complete")
    }

    // MARK: - Guards & Process Lifecycle

    private func ensureHostedSmokeEnvironment() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SECRETEO_HOSTED_SMOKE"] == "1" else {
            throw SmokeError.unsafeEnvironment("SECRETEO_HOSTED_SMOKE is not set to 1")
        }
        guard env["APP_SANDBOX_CONTAINER_ID"] == nil else {
            throw SmokeError.unsafeEnvironment("test runner is sandboxed")
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion == 15 else {
            throw SmokeError.unsafeEnvironment("expected macOS 15, found \(version.majorVersion).\(version.minorVersion)")
        }
        guard FileManager.default.isExecutableFile(atPath: Self.executablePath) else {
            throw SmokeError.unsafeEnvironment("\(Self.executablePath) is missing or not executable")
        }
    }

    @MainActor
    private func spinRunLoop(for seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let remaining = deadline.timeIntervalSinceNow
            let slice = min(0.1, max(0.01, remaining))
            RunLoop.main.run(until: Date().addingTimeInterval(slice))
        }
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            spinRunLoop(for: 0.1)
        }
        return condition()
    }

    @MainActor
    private func terminateSecreteo() throws {
        try ensureHostedSmokeEnvironment()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID)
        for instance in running {
            _ = instance.terminate()
        }
        if !waitUntil(timeout: 10, condition: {
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
        }) {
            for instance in NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID) {
                _ = instance.forceTerminate()
            }
            _ = waitUntil(timeout: 5) {
                NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
            }
        }
    }

    private func resetSecreteoState() throws {
        try ensureHostedSmokeEnvironment()
        let supportDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(Self.bundleID, isDirectory: true)
        if FileManager.default.fileExists(atPath: supportDir.path) {
            try FileManager.default.removeItem(at: supportDir)
        }
        let deleteResult = try runProcess("/usr/bin/defaults", arguments: ["delete", Self.bundleID])
        if deleteResult.status != 0 && deleteResult.status != 1 {
            throw SmokeError.commandFailed("defaults delete exited \(deleteResult.status): \(deleteResult.stderr)")
        }
        try writeAndVerifyDefault(key: "SUEnableAutomaticChecks", flag: "-bool", value: "false", expectedRead: "0")
        try writeAndVerifyDefault(key: "SUHasLaunchedBefore", flag: "-bool", value: "true", expectedRead: "1")
    }

    private func writeAndVerifyDefault(key: String, flag: String, value: String, expectedRead: String) throws {
        let write = try runProcess("/usr/bin/defaults", arguments: ["write", Self.bundleID, key, flag, value])
        guard write.status == 0 else {
            throw SmokeError.commandFailed("defaults write \(key) exited \(write.status): \(write.stderr)")
        }
        let read = try runProcess("/usr/bin/defaults", arguments: ["read", Self.bundleID, key])
        let actual = read.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard read.status == 0, actual == expectedRead else {
            throw SmokeError.unexpectedState("defaults read \(key) returned '\(actual)' (status \(read.status)), expected '\(expectedRead)'")
        }
    }

    @MainActor
    private func launchSecreteoOnce() throws -> pid_t {
        try ensureHostedSmokeEnvironment()
        let open = try runProcess("/usr/bin/open", arguments: ["-a", Self.appPath, "--args", "-AppleLanguages", "(en)"])
        guard open.status == 0 else {
            throw SmokeError.commandFailed("open exited \(open.status): \(open.stderr)")
        }
        var foundPID: pid_t?
        let appeared = waitUntil(timeout: 15) {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID)
            guard apps.count == 1 else { return false }
            let pid = apps[0].processIdentifier
            guard pid > 0, kill(pid, 0) == 0 else { return false }
            foundPID = pid
            return true
        }
        guard appeared, let pid = foundPID else {
            throw SmokeError.unexpectedState("Secreteo did not launch cleanly as a single running process")
        }
        return pid
    }

    @MainActor
    private func assertSameProcessAlive(_ expectedPID: pid_t, app: XCUIApplication, context: String) {
        spinRunLoop(for: 0.2)
        XCTAssertEqual(kill(expectedPID, 0), 0, "Secreteo PID \(expectedPID) exited (\(context))")
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).map(\.processIdentifier)
        XCTAssertEqual(pids, [expectedPID], "Running Secreteo PIDs drifted from \(expectedPID) (\(context))")
        XCTAssertNotEqual(app.state, .notRunning, "XCUIApplication reports notRunning (\(context))")
    }

    @MainActor
    private func reopenSecreteo(expectedPID: pid_t, app: XCUIApplication) throws {
        assertSameProcessAlive(expectedPID, app: app, context: "before reopen")
        let open = try runProcess("/usr/bin/open", arguments: [Self.appPath])
        guard open.status == 0 else {
            throw SmokeError.commandFailed("reopen exited \(open.status): \(open.stderr)")
        }
        assertSameProcessAlive(expectedPID, app: app, context: "after reopen")
    }

    // MARK: - UI Helpers

    @MainActor
    private func control(in app: XCUIApplication, identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func reveal(
        _ element: XCUIElement,
        in root: XCUIElement,
        expectedPID: pid_t,
        app: XCUIApplication
    ) -> Bool {
        assertSameProcessAlive(expectedPID, app: app, context: "before reveal")
        guard app.windows.firstMatch.exists else { return false }
        if element.exists && element.isHittable { return true }

        for _ in 0..<8 {
            if element.exists && element.isHittable { return true }
            assertSameProcessAlive(expectedPID, app: app, context: "during reveal down")
            guard app.windows.firstMatch.exists else { return false }
            root.scroll(byDeltaX: 0, deltaY: -400)
            spinRunLoop(for: 0.1)
        }
        for _ in 0..<16 {
            if element.exists && element.isHittable { return true }
            assertSameProcessAlive(expectedPID, app: app, context: "during reveal up")
            guard app.windows.firstMatch.exists else { return false }
            root.scroll(byDeltaX: 0, deltaY: 400)
            spinRunLoop(for: 0.1)
        }
        return waitUntil(timeout: 5) { element.exists && element.isHittable }
    }

    @MainActor
    private func renderedText(of element: XCUIElement) -> String {
        [element.value as? String, element.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        spinRunLoop(for: 0.5)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func runProcess(_ executable: String, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, out, err)
    }
}
