import ApplicationServices
import DictationKit
import Foundation
import SpeechCore
import Testing

@testable import DictationSession

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationCursorContextTests {
    private final class PolishRecorder {
        var vocabularies: [[String]] = []
        var contextTerms: [[String]] = []
    }

    private func dictate(
        _ harness: DictationControllerHarness, _ dependencies: DictationSessionDependencies
    ) async throws {
        harness.controller.toggle(using: dependencies)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
    }

    private static func dummyElementBox(pid: pid_t = 777) -> DictationBrowserURLReader.AXElementBox {
        DictationBrowserURLReader.AXElementBox(element: AXUIElementCreateApplication(pid))
    }

    private static func destination(
        harness: DictationControllerHarness?,
        processID: pid_t = 777,
        bundleIdentifier: String? = "com.example.Editor",
        hasElement: Bool = true,
        matchesFocus: @escaping () -> Bool = { true }
    ) -> CapturedDictationDestination {
        var dest = CapturedDictationDestination(
            name: "Editor", processID: processID, bundleIdentifier: bundleIdentifier, canRetry: true
        ) { text in
            harness?.insertions.append(text)
            return .verified
        }
        if hasElement { dest.cursorContextElement = dummyElementBox(pid: processID) }
        dest.matchesCapturedFocus = matchesFocus
        return dest
    }

    @Test
    func rangeExtractionClampsBoundsAndRejectsInvalidValues() {
        #expect(DictationCursorContextReader.extractPrecedingRange(location: 0, characterCount: 100) == nil)
        #expect(DictationCursorContextReader.extractPrecedingRange(location: -1, characterCount: 100) == nil)
        #expect(DictationCursorContextReader.extractPrecedingRange(location: 10, characterCount: 0) == nil)
        #expect(DictationCursorContextReader.extractPrecedingRange(location: 101, characterCount: 100) == nil)
        #expect(
            DictationCursorContextReader.extractPrecedingRange(location: 50, characterCount: 100)
                == NSRange(location: 0, length: 50))
        #expect(
            DictationCursorContextReader.extractPrecedingRange(location: 300, characterCount: 500)
                == NSRange(location: 60, length: 240))
    }

    /// The label may have been cut off with the text before the window, so its value is near the left edge.
    @Test
    func aWindowCutMidFieldGivesNoHintNearItsLeftEdge() {
        func terms(_ raw: String, midField: Bool) -> [String] {
            DictationCursorContextReader.extractTerms(from: raw, startsMidField: midField)
        }
        let cut = "word: abc HorseBattery " + String(repeating: "we met again today ", count: 4) + "with Ospino"
        #expect(terms(cut, midField: true) == ["Ospino"])
        #expect(terms(cut, midField: false).contains("HorseBattery"))
        #expect(terms(String(repeating: "x", count: 90) + "HorseBattery Ospino", midField: true) == ["Ospino"])
        #expect(terms("rect \"abc HorseBattery\" Ospino", midField: true).isEmpty)
        #expect(terms(String(repeating: "x", count: 240), midField: true).isEmpty)
    }

    @Test
    func aWindowThatMentionsASecretGivesNoHints() {
        func synthetic(_ parts: String...) -> String { parts.joined() }
        let hint = " DictationCapsuleView"
        let cases: [(raw: String, midField: Bool)] = [
            (synthetic("tion:  \"Bea", "rer MySecretToken", hint), true),
            (synthetic("Author", "ization: bea", "rer MySecretToken", hint), false),
            (synthetic("Author", "ization: \"bea", "rer MySecretToken\"", hint), false),
            (synthetic("Author", "ization:bea", "rer MySecretToken", hint), false),
            (synthetic("Author", "ization: ba", "sic dXNlcjpwYXNz", hint), false),
            (synthetic("Author", "ization: ba", "sic MyBasicPass", hint), false),
            (synthetic("pass", "word: CorrectHorseBattery", hint), false),
            (synthetic("pass", "word: Hunter2Pass", hint), false),
            (synthetic("pass", "wd=MyPasswdValue", hint), false),
            (synthetic("p", "wd: MyPwdValue", hint), false),
            (synthetic("sec", "ret: MySecretValue", hint), false),
            (synthetic("tok", "en=MyTokenValue", hint), false),
            (synthetic("api_", "key=MySecretKeyValue", hint), false),
            (synthetic("api", "key: MyApiKeyValue", hint), false),
            (synthetic("Author", "ization: Tok", "en myApiToken", hint), false),
            (synthetic("x-api-", "key: MyCustomApiKey", hint), false),
            (synthetic("example.com/reset?tok", "en=MySecretToken", hint), false),
            (synthetic("example.com/reset?a=1&k", "ey=MyQueryKey", hint), false),
            (synthetic("example.com/reset?secret_", "key=MyQuerySecret", hint), false),
            (synthetic("example.com/reset?access_", "token=MyAccessToken", hint), false),
            (synthetic("example.com/reset?client_", "secret=MyClientSecret", hint), false),
            (synthetic("{\"pass", "word\": \"SecretValue\"}", hint), false),
            (synthetic("{\"api_", "key\": \"MySecretKey\"}", hint), false),
            (synthetic("{\"tok", "en\": \"MySecretToken\"}", hint), false),
            (synthetic("{\"Author", "ization\": \"Tok", "en myApiToken\"}", hint), false),
            (synthetic("'pass", "word': 'SecretValue'", hint), false),
            (synthetic("access_", "token=MyAccessToken", hint), false),
            (synthetic("client_", "secret=MyClientSecret", hint), false),
            (synthetic("auth_", "token=MyAuthToken", hint), false),
            (synthetic("db_", "password=MyDbPassword", hint), false),
            (synthetic("MY_API_", "KEY=MyEnvSecret", hint), false),
            (synthetic("pass", "word: \"My SecretPass\"", hint), false),
            (synthetic("tok", "en: \"Secret WithSpaces\"", hint), false),
            (synthetic("tion: Tok", "en myApiToken Ospino"), true),
            (synthetic("x pass", "word: CorrectHorse done "), true),
            (synthetic("pass", "word: Abc;HunterPass Ospino"), false),
            (synthetic("pass", "word=Abc,HunterPass Ospino"), false),
            (synthetic("pass", "word is HunterPass"), false),
            (synthetic("My pass", "word is HunterDragon"), false),
            (synthetic("PASS", "WORD_PROD=CorrectHorse"), false),
            (synthetic("pass", "phrase: HunterPass"), false),
            (synthetic("contra", "seña: MiClaveSecreta"), false),
            (synthetic("CONTRA", "SEN\u{0303}A: MiValorPropio"), false),
            (synthetic("cla", "ve: MiValorPropio"), false),
            (synthetic("PRIVATE_", "KEY=MySecretValue"), false),
            (synthetic("SECRET_ACCESS_", "KEY=MyOwnValue"), false),
            (synthetic("AWS_SECRET_ACCESS_", "KEY=MyOwnValue"), false),
            (synthetic("API ", "key: MasterVaultKey"), false),
            (synthetic("Encryption ", "key is MyOwnValue"), false),
            (synthetic("auth: \"Ba", "sic MyOwnValue\""), false)
        ]
        for item in cases {
            let terms = DictationCursorContextReader.extractTerms(from: item.raw, startsMidField: item.midField)
            #expect(terms.isEmpty, "Leaked from: \(item.raw) -> \(terms)")
        }
    }

    @Test(arguments: [
        ("a basic PostgreSQL setup for Ospino", ["PostgreSQL", "Ospino"]),
        ("Secreteo and the secretary met Xochitl in the passage", ["Secreteo", "Xochitl"]),
        // The number check would refuse the whole rewrite over a term with a digit.
        ("OAuth2Client and EC2 in DictationCapsuleView", ["DictationCapsuleView"])
    ])
    func ordinaryTextStillGivesHints(_ raw: String, _ expected: [String]) {
        #expect(DictationCursorContextReader.extractTerms(from: raw, startsMidField: false) == expected)
    }

    @Test
    func boundedStringAndSurrogateSafeSpanAdjustmentEnforceLimits() {
        #expect(DictationCursorContextReader.boundedString("hello", requestedLength: 5, maximumLength: 240) == "hello")
        #expect(DictationCursorContextReader.boundedString("hello!", requestedLength: 5, maximumLength: 240) == nil)
        #expect(
            DictationCursorContextReader.boundedString(
                String(repeating: "a", count: 241), requestedLength: 300, maximumLength: 240) == nil)

        let base = NSRange(location: 10, length: 6)
        #expect(DictationCursorContextReader.surrogateSafeAdjustedSpan(base, text: "abcdef") == base)
        let lowLeading = String(utf16CodeUnits: [0xDC00, 0x0061, 0x0062, 0x0063, 0x0064, 0x0065], count: 6)
        #expect(
            DictationCursorContextReader.surrogateSafeAdjustedSpan(base, text: lowLeading)
                == NSRange(location: 11, length: 5))
        let highTrailing = String(utf16CodeUnits: [0x0061, 0x0062, 0x0063, 0x0064, 0x0065, 0xD800], count: 6)
        #expect(
            DictationCursorContextReader.surrogateSafeAdjustedSpan(base, text: highTrailing)
                == NSRange(location: 10, length: 5))
        let bothSplit = String(utf16CodeUnits: [0xDC00, 0x0061, 0xD800], count: 3)
        #expect(
            DictationCursorContextReader.surrogateSafeAdjustedSpan(
                NSRange(location: 10, length: 3), text: bothSplit)
                == NSRange(location: 11, length: 1))
        let onlySplit = String(utf16CodeUnits: [0xDC00, 0xD800], count: 2)
        #expect(
            DictationCursorContextReader.surrogateSafeAdjustedSpan(
                NSRange(location: 10, length: 2), text: onlySplit) == nil)
    }

    @Test
    func processAndAttachmentGuardsAllowWebKitHelpersAndRefuseOwnOrZeroPID() {
        #expect(DictationCursorContextReader.isPermittedProcess(elementPID: 0, ownProcessID: 42) == false)
        #expect(DictationCursorContextReader.isPermittedProcess(elementPID: 42, ownProcessID: 42) == false)
        #expect(DictationCursorContextReader.isPermittedProcess(elementPID: 99, ownProcessID: 42) == true)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .regular, hasReadback: false, processID: 777, ownProcessID: 42) == false)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .secure, hasReadback: true, processID: 777, ownProcessID: 42) == false)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .regular, hasReadback: true, processID: 42, ownProcessID: 42) == false)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .regular, hasReadback: true, processID: 0, ownProcessID: 42) == false)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .regular, hasReadback: true, processID: 777, ownProcessID: 42,
                isSecureEventInputEnabled: { false }) == true)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .regular, hasReadback: true, processID: 777,
                bundleIdentifier: "com.apple.Terminal", ownProcessID: 42,
                isSecureEventInputEnabled: { false }) == false)
        #expect(
            TextInserter.shouldAttachCursorContext(
                security: .regular, hasReadback: true, processID: 777,
                bundleIdentifier: "com.example.Editor", ownProcessID: 42,
                isSecureEventInputEnabled: { true }) == false)
        #expect(DictationScreenVocabularyReader.isSecure(role: "AXSecureTextField", subrole: nil) == true)
        #expect(DictationScreenVocabularyReader.isSecure(role: "AXTextField", subrole: "AXSecureTextField") == true)
        #expect(DictationScreenVocabularyReader.isSecure(role: "AXTextArea", subrole: nil) == false)
    }

    @Test
    func cursorContextFeedsOnlyPolishWithoutLeakingToVocabularyOrPersisting() async throws {
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set("Ospino", forKey: DictationController.vocabularyKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        let recorder = PolishRecorder()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in ["DictationCapsuleView", "Ospino"] }
        deps.polishDictation = { text, _, vocabulary, _, _ in
            recorder.vocabularies.append(vocabulary)
            recorder.contextTerms.append(PolishDictation.contextTerms)
            return .polished("Open DictationCapsuleView")
        }

        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }

        #expect(harness.insertions == ["Open DictationCapsuleView"])
        #expect(recorder.vocabularies == [["Ospino"]])
        #expect(recorder.contextTerms == [["DictationCapsuleView", "Ospino"]])
        #expect(harness.controller.cursorContextTask == nil)
        #expect(harness.defaults.string(forKey: DictationController.vocabularyKey) == "Ospino")
        #expect(harness.defaults.bool(forKey: DictationCursorContextReader.defaultsKey) == true)
    }

    @Test(arguments: [
        (DictationTextMode.literal, "ollama"), (.clean, "ollama"), (.polish, "lmStudio"), (.polish, "custom")
    ])
    func otherModesAndServersNeverStartCursorContextRead(_ mode: DictationTextMode, _ server: String) async throws {
        actor Counter {
            var count = 0
            func bump() { count += 1 }
        }
        let counter = Counter()
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        harness.set(mode.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(DictationPolishEngine.ollama.rawValue, forKey: DictationPolishEngine.defaultsKey)
        harness.set(server, forKey: DictationPolishEngine.localServerPresetKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in
            await counter.bump()
            return ["DictationCapsuleView"]
        }

        try await dictate(harness, deps)
        try await eventually { harness.insertions.count == 1 }
        #expect(await counter.count == 0)
    }

    /// The one-shot shortcut decides the read, whatever the saved mode is.
    @Test(arguments: [(DictationTextMode.literal, DictationTextMode.polish, 1), (.polish, .literal, 0)])
    func aOneShotModeDecidesTheCursorContextRead(
        _ saved: DictationTextMode, _ oneShot: DictationTextMode, _ expectedReads: Int
    ) async throws {
        actor Counter {
            var count = 0
            func bump() { count += 1 }
        }
        let counter = Counter()
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(saved.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        let recorder = PolishRecorder()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in
            await counter.bump()
            return ["DictationCapsuleView"]
        }
        deps.polishDictation = { text, _, _, _, _ in
            recorder.contextTerms.append(PolishDictation.contextTerms)
            return .polished(text)
        }

        harness.controller.handleSecondaryHotkeyPress(using: deps, mode: oneShot, at: harness.now)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.handleSecondaryHotkeyRelease(at: harness.now)
        try await eventually { harness.insertions.count == 1 }

        #expect(await counter.count == expectedReads)
        #expect(recorder.contextTerms == Array(repeating: ["DictationCapsuleView"], count: expectedReads))
    }

    @Test
    func focusChangeAtStopDropsCursorContextTerms() async throws {
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        var focusValid = true
        let recorder = PolishRecorder()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in
            Self.destination(harness: harness, matchesFocus: { focusValid })
        }
        deps.readCursorContext = { _, _ in ["DictationCapsuleView"] }
        deps.polishDictation = { text, _, _, _, _ in
            recorder.contextTerms.append(PolishDictation.contextTerms)
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        focusValid = false
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }

        #expect(recorder.contextTerms == [[]])
    }

    @Test
    func aDictationPolishedInPartsSendsCursorContextOnlyAfterStop() async throws {
        let first = "First complete sentence with enough words to flush."
        let harness = DictationControllerHarness(text: first)
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)
        harness.controller.incrementalPolish = DictationIncrementalPolish(streamsFrom: 0, minCharacters: 40)

        let recorder = PolishRecorder()
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in ["DictationCapsuleView"] }
        deps.polishDictation = { text, _, _, _, _ in
            recorder.contextTerms.append(PolishDictation.contextTerms)
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == first }
        for (start, text) in [(4, "Open the dictation capsule view here."), (8, "Thanks.")] {
            harness.transcriptOutput?.yield(TranscriptSegment(
                meetingID: MeetingID(), channel: .microphone, text: text,
                startTime: TimeInterval(start), endTime: TimeInterval(start + 1)))
            try await eventually { harness.controller.partialText == text }
        }
        try await eventually { recorder.contextTerms.count == 1 }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }

        #expect(recorder.contextTerms == [[], ["DictationCapsuleView"]])
    }

    @Test
    func secureEventInputEnabledAtSettleDropsCursorContextTermsOnMainActor() async throws {
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        final class SecureFlag { var enabled = false }
        let secureFlag = SecureFlag()
        let recorder = PolishRecorder()
        var deps = harness.dependencies
        deps.isSecureEventInputEnabled = { secureFlag.enabled }
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in ["DictationCapsuleView"] }
        deps.polishDictation = { text, _, _, _, _ in
            recorder.contextTerms.append(PolishDictation.contextTerms)
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        secureFlag.enabled = true
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.insertions.count == 1 }

        #expect(recorder.contextTerms == [[]])
    }

    @Test
    func cancelDuringHungSettleExitsCleanlyWithoutOpeningPanelOrTouchingNextSession() async throws {
        final class CancelKeyStub: GlobalHotkeyRegistration {
            let onUnregister: () -> Void
            init(_ onUnregister: @escaping () -> Void) { self.onUnregister = onUnregister }
            func unregister() { onUnregister() }
        }
        actor Probe {
            var started = false
            func markStarted() { started = true }
        }
        let probe = Probe()
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        var polishCalls = 0
        var unregisteredCount = 0
        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.registerCancelKey = { _ in CancelKeyStub { unregisteredCount += 1 } }
        deps.readCursorContext = { _, _ in
            await probe.markStarted()
            try? await Task.sleep(for: .seconds(2))
            return ["DictationCapsuleView"]
        }
        deps.polishDictation = { text, _, _, _, _ in
            await MainActor.run { polishCalls += 1 }
            return .polished(text)
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        try #require(await TestPolling.untilAsync { await probe.started })
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.phase == .delivering }
        harness.controller.cancel()
        #expect(harness.controller.panel.isShown == false)

        // Start a second session immediately; the first session's drained settle must not touch it.
        let unregistrationsBeforeSecond = unregisteredCount
        var secondDeps = harness.dependencies
        secondDeps.registerCancelKey = { _ in CancelKeyStub { unregisteredCount += 1 } }
        secondDeps.captureDestination = { [weak harness] in Self.destination(harness: harness, hasElement: false) }
        harness.controller.toggle(using: secondDeps)
        try await eventually { harness.controller.partialText == harness.text }

        // Allow any resumed settle task from session 1 to drain.
        try await Task.sleep(for: .milliseconds(80))
        #expect(polishCalls == 0)
        #expect(harness.insertions.isEmpty)
        #expect(harness.controller.phase == .listening)
        #expect(unregisteredCount == unregistrationsBeforeSecond)
        #expect(harness.controller.cancelKey != nil)
    }

    @Test
    func completeSessionAndSystemSleepCancelActiveCursorContextRead() async throws {
        actor Probe {
            var started = false
            var cancelled = false
            func markStarted() { started = true }
            func markCancelled() { cancelled = true }
            func reset() { started = false; cancelled = false }
        }
        let probe = Probe()
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.polish.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in
            await probe.markStarted()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            await probe.markCancelled()
            return ["DictationCapsuleView"]
        }

        // completeSession(id:) cancels active read.
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        try #require(await TestPolling.untilAsync { await probe.started })
        let firstID = try #require(harness.controller.activeSessionID)
        harness.controller.completeSession(id: firstID)
        #expect(harness.controller.cursorContextTask == nil)
        #expect(await TestPolling.untilAsync { await probe.cancelled })
        harness.controller.cancel()

        // systemWillSleep() cancels active read even during the dispatched-delivering early return.
        await probe.reset()
        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        try #require(await TestPolling.untilAsync { await probe.started })
        let secondID = try #require(harness.controller.activeSessionID)
        harness.controller.phase = .delivering
        harness.controller.dispatched = (secondID, false)
        harness.controller.lastText.onSystemSleep?()
        #expect(harness.controller.cursorContextTask == nil)
        #expect(await TestPolling.untilAsync { await probe.cancelled })
    }

    @Test
    func midSessionModeSwitchStartsAndCancelsCursorContextRead() async throws {
        actor Probe {
            var started = false
            var cancelled = false
            func markStarted() { started = true }
            func markCancelled() { cancelled = true }
        }
        let probe = Probe()
        let harness = DictationControllerHarness(text: "open dictation capsule view")
        defer { harness.controller.cancel() }
        harness.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)

        var deps = harness.dependencies
        deps.captureDestination = { [weak harness] in Self.destination(harness: harness) }
        deps.readCursorContext = { _, _ in
            await probe.markStarted()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            await probe.markCancelled()
            return ["DictationCapsuleView"]
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text }
        #expect(harness.controller.cursorContextTask == nil)

        harness.controller.selectTextMode(.polish)
        try #require(await TestPolling.untilAsync { await probe.started })
        #expect(harness.controller.cursorContextTask != nil)

        harness.controller.selectTextMode(.clean)
        #expect(harness.controller.cursorContextTask == nil)
        #expect(await TestPolling.untilAsync { await probe.cancelled })
    }

    @Test
    func browserDomainResolutionAtDeliveryStartsNoCursorRead() async throws {
        actor Counter {
            var count = 0
            func bump() { count += 1 }
        }
        let counter = Counter()
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        harness.controller.browserDomainAwaitBudget = .seconds(1)
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", mode: .clean),
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", domain: "github.com", mode: .polish)
        ], in: harness.defaults, temporary: true)

        var releaseHost: CheckedContinuation<String?, Never>?
        let hostTask = Task<String?, Never> {
            await withCheckedContinuation { continuation in releaseHost = continuation }
        }
        var deps = harness.dependencies
        deps.readCursorContext = { _, _ in
            await counter.bump()
            return ["DictationCapsuleView"]
        }
        deps.polishDictation = { text, _, _, _, _ in .polished(text) }
        deps.captureDestination = { [weak harness] in
            var dest = Self.destination(harness: harness, bundleIdentifier: "com.apple.Safari")
            dest.domainTask = hostTask
            return dest
        }

        try await dictate(harness, deps)
        try await eventually { releaseHost != nil && harness.controller.browserDomainWatcher == nil }
        releaseHost?.resume(returning: "github.com")
        try await eventually { harness.insertions.count == 1 }
        #expect(await counter.count == 0)
    }

    @Test
    func browserDomainResolvingAwayFromPolishCancelsInFlightCursorRead() async throws {
        actor Probe {
            var started = false
            var cancelled = false
            func markStarted() { started = true }
            func markCancelled() { cancelled = true }
        }
        let probe = Probe()
        let harness = DictationControllerHarness(text: "check the build")
        defer { harness.controller.cancel() }
        harness.set(true, forKey: DictationCursorContextReader.defaultsKey)
        try DictationTextPreferences.storeProfiles([
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", mode: .polish),
            DictationApplicationTextProfile(bundleIdentifier: "com.apple.Safari", domain: "notes.example", mode: .clean)
        ], in: harness.defaults, temporary: true)

        var releaseHost: CheckedContinuation<String?, Never>?
        let hostTask = Task<String?, Never> {
            await withCheckedContinuation { continuation in releaseHost = continuation }
        }
        var deps = harness.dependencies
        deps.readCursorContext = { _, _ in
            await probe.markStarted()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            await probe.markCancelled()
            return ["DictationCapsuleView"]
        }
        deps.captureDestination = { [weak harness] in
            var dest = Self.destination(harness: harness, bundleIdentifier: "com.apple.Safari")
            dest.domainTask = hostTask
            return dest
        }

        harness.controller.toggle(using: deps)
        try await eventually { harness.controller.partialText == harness.text && releaseHost != nil }
        try #require(await TestPolling.untilAsync { await probe.started })
        #expect(harness.controller.cursorContextTask != nil)

        releaseHost?.resume(returning: "notes.example")
        try await eventually { harness.controller.textPolicy.mode == .clean }
        #expect(harness.controller.cursorContextTask == nil)
        #expect(await TestPolling.untilAsync { await probe.cancelled })
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition(), "The real controller must reach the asserted lifecycle boundary")
    }
}
