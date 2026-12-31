import DictationKit
import DictationStore
import Foundation
import LiveSpeech
import SpeechCore
import XCTest

@testable import DictationSession

final class DictationIntentTests: XCTestCase {
    @MainActor
    func testDictationRequestsAreAnsweredNowAndNeverReplayed() async throws {
        let previous = SecreteoAppIntentBridge.dictationHandler
        defer { SecreteoAppIntentBridge.dictationHandler = previous }
        SecreteoAppIntentBridge.dictationHandler = nil
        XCTAssertEqual(SecreteoAppIntentBridge.requestDictation(.toggle), .notReady, "nobody listening yet")

        var handled: [SecreteoAppIntentBridge.DictationRequest] = []
        SecreteoAppIntentBridge.dictationHandler = { request in
            handled.append(request)
            return request == .pasteLast ? .nothingToPaste : .accepted
        }
        XCTAssertTrue(handled.isEmpty, "a request made before launch is not replayed")

        _ = try await DictateIntent().perform()
        do {
            _ = try await PasteLastDictationIntent().perform()
            XCTFail("an empty paste must say so")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .nothingToPaste)
        }
        XCTAssertEqual(handled, [.toggle, .pasteLast])
    }

    @MainActor
    func testWithoutDictationTheActionsSayItIsUnavailable() async {
        let previous = (
            SecreteoAppIntentBridge.dictationHandler,
            SecreteoAppIntentBridge.textDictationHandler,
            SecreteoAppIntentBridge.dictationReader,
            SecreteoAppIntentBridge.historyIsUnavailable)
        defer {
            SecreteoAppIntentBridge.dictationHandler = previous.0
            SecreteoAppIntentBridge.textDictationHandler = previous.1
            SecreteoAppIntentBridge.dictationReader = previous.2
            SecreteoAppIntentBridge.historyIsUnavailable = previous.3
        }
        DictationFeature.answerIntentsWithoutDictation()
        XCTAssertEqual(SecreteoAppIntentBridge.requestDictation(.toggle), .unavailable)
        let actions: [(String, @MainActor () async throws -> Void)] = [
            ("Dictate", { _ = try await DictateIntent().perform() }),
            ("DictateText", { _ = try await DictateTextIntent().perform() }),
            ("Search", { _ = try await SearchDictationsIntent().perform() }),
            ("Open", { _ = try await OpenDictationsIntent().perform() })
        ]
        for (name, perform) in actions {
            do {
                try await perform()
                XCTFail("\(name) must say a build without dictation cannot run it")
            } catch {
                XCTAssertEqual(error as? SecreteoDictationIntentError, .unavailable, name)
            }
        }
    }

    func testSearchSaysUnavailableWhenTheHistoryCannotBeRead() async {
        let reader = AppDictationIntentReader(store: UnavailableDictationStore(error: DictationStoreError.newerSchema))
        do {
            _ = try await SecreteoDictationSearchAction.search("report", limit: 10, reader: reader)
            XCTFail("an unreadable history must say so")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .historyUnavailable)
        }
    }

    @MainActor
    func testOutcomesFollowTheAdmissionAndPhase() async {
        func outcome(
            _ request: SecreteoAppIntentBridge.DictationRequest, refusal: DictationAdmissionRefusal? = nil,
            phase: DictationController.Phase = .idle, pastable: Bool = true
        ) -> SecreteoAppIntentBridge.DictationRequestOutcome {
            DictationController.dictationIntentOutcome(
                for: request, refusal: refusal, phase: phase, hasPastableText: pastable)
        }
        XCTAssertEqual(outcome(.toggle, refusal: .dictationOff), .dictationOff)
        XCTAssertEqual(outcome(.pasteLast, refusal: .dictationOff), .dictationOff)
        XCTAssertEqual(outcome(.toggle, refusal: .notOwner), .notOwner)
        XCTAssertEqual(outcome(.pasteLast, refusal: .notOwner), .notOwner)
        XCTAssertEqual(outcome(.toggle, refusal: .unavailable(.legacyPeerActive)), .unavailable)
        XCTAssertEqual(outcome(.toggle, refusal: .transferring), .busy)
        XCTAssertEqual(outcome(.toggle, refusal: .busy), .busy)
        XCTAssertEqual(outcome(.toggle), .accepted)
        XCTAssertEqual(outcome(.toggle, phase: .listening), .accepted, "a second run finishes the dictation")
        XCTAssertEqual(outcome(.toggle, phase: .delivering), .busy)
        XCTAssertEqual(outcome(.pasteLast, phase: .listening), .busy)
        XCTAssertEqual(outcome(.pasteLast, pastable: false), .nothingToPaste)
        XCTAssertEqual(outcome(.pasteLast), .accepted)
        XCTAssertEqual(outcome(.toggle, phase: .recovery(.cancelled)), .busy)
        XCTAssertEqual(outcome(.pasteLast, phase: .recovery(.cancelled)), .accepted, "like the menu's Paste last")
    }

    @MainActor
    func testAnIntentNeverStartsOrPastesWhileAnotherAppOwnsDictation() async {
        let harness = DictationControllerHarness(text: "Send the report.")
        defer { harness.controller.cancel() }
        harness.controller.lastText.remember("Envía el informe.")
        var asked: [DictationAdmissionKind] = []
        var refused = harness.dependencies
        refused.admission = DictationAdmission(
            acquire: { kind in asked.append(kind); return .failure(.notOwner) }, isEligible: { false })

        XCTAssertEqual(harness.controller.performIntent(.toggle, using: refused), .notOwner)
        XCTAssertEqual(harness.controller.performIntent(.pasteLast, using: refused), .notOwner)
        for _ in 0..<5 { await Task.yield() }

        XCTAssertEqual(asked, [.global, .global], "asked through the shortcut's admission")
        XCTAssertEqual(harness.controller.phase, .idle)
        XCTAssertEqual(harness.loads, 0, "no model load and no capture")
        XCTAssertTrue(harness.insertions.isEmpty)
        XCTAssertEqual(harness.controller.lastText.current, "Envía el informe.", "the refusal keeps the text")
    }

    @MainActor
    func testAnIntentDictatesAndPastesLikeTheShortcutAfterAskingFirst() async {
        func run(_ act: (DictationControllerHarness, DictationSessionDependencies,
                         SecreteoAppIntentBridge.DictationRequest) -> Void) async -> (Int, [String]) {
            let text = "Send the report."
            let harness = DictationControllerHarness(text: text)
            defer { harness.controller.cancel() }
            var asked = 0
            var owner = harness.dependencies
            owner.admission = DictationAdmission(
                acquire: { _ in asked += 1; return .success(DictationLease()) }, isEligible: { true })
            act(harness, owner, .toggle)
            let heard = await TestPolling.until { harness.controller.partialText == text }
            XCTAssertTrue(heard)
            harness.now = harness.now.addingTimeInterval(1)
            act(harness, owner, .toggle)
            let delivered = await TestPolling.until { harness.insertions == [text] }
            XCTAssertTrue(delivered)
            act(harness, owner, .pasteLast)
            _ = await TestPolling.until { harness.insertions == [text, text] }
            return (asked, harness.insertions)
        }
        let shortcut = await run { harness, dependencies, request in
            switch request {
            case .toggle: harness.controller.toggle(using: dependencies)
            case .pasteLast: harness.controller.pasteLastDictation(using: dependencies)
            }
        }
        let intent = await run { harness, dependencies, request in
            XCTAssertEqual(harness.controller.performIntent(request, using: dependencies), .accepted)
        }
        XCTAssertEqual(intent.1, shortcut.1)
        XCTAssertEqual(intent.0, shortcut.0 + 2, "the start and the paste each ask before acting; finishing does not")
    }

    @MainActor
    func testAPasteThatSendsNothingSaysWhy() {
        let harness = DictationControllerHarness(text: "Send the report.")
        defer { harness.controller.cancel() }
        harness.controller.lastText.remember("Envía el informe.")
        var noAccessibility = harness.dependencies
        noAccessibility.admission = .open
        noAccessibility.canInsert = { false }

        XCTAssertEqual(harness.controller.performIntent(.pasteLast, using: noAccessibility), .needsAccessibility)
        XCTAssertTrue(harness.insertions.isEmpty)
    }

    @MainActor
    func testTheAppRefusesAnIntentWhileAnOlderPortavozDictates() async throws {
        let suite = ScratchDefaults("DictationIntentTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-seed-dictation-legacy-peer"], defaults: defaults)
        feature.start()
        let refused = await TestPolling.until { feature.unavailableMessage != nil }
        XCTAssertTrue(refused)

        XCTAssertEqual(feature.performDictationIntent(.toggle), .notOwner)
        XCTAssertEqual(feature.performDictationIntent(.pasteLast), .notOwner)
        XCTAssertEqual(feature.controller.phase, .idle)
    }

    @MainActor
    func testOpenDictationsRoutesWithItsSearchEvenBeforeTheAppCanShowIt() async throws {
        let previous = SecreteoAppIntentBridge.navigationHandler
        defer { SecreteoAppIntentBridge.navigationHandler = previous }
        SecreteoAppIntentBridge.navigationHandler = nil
        _ = SecreteoAppIntentBridge.consumeNavigationRequest()

        let intent = OpenDictationsIntent()
        intent.search = "  informe  "
        _ = try await intent.perform()

        var shown: [SecreteoAppIntentBridge.NavigationRequest] = []
        SecreteoAppIntentBridge.navigationHandler = {
            SecreteoAppIntentBridge.consumeNavigationRequest().map { shown.append($0) }
        }
        XCTAssertEqual(shown, [.dictations("informe")], "a request made while opening is shown once the app can")
        XCTAssertNil(SecreteoAppIntentBridge.consumeNavigationRequest())
    }

    func testOpenDictationsComesForwardBeforeMacOS26() {
        XCTAssertTrue(OpenDictationsIntent.openAppWhenRun)
    }

    func testSearchReadsOnlyWhileTheHistoryIsSharedWithAgentsAndShortcuts() async throws {
        let store = try DictationStore.inMemory()
        let now = Date()
        let policy = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, exposesToAgents: false, at: now)
        for (offset, text) in ["Send the report on Friday.", "No borres estas notas."].enumerated() {
            _ = try await store.recordDictation(
                DictationRecord(
                    id: DictationRecordID(), createdAt: now.addingTimeInterval(Double(offset)), duration: 1,
                    text: text, originalText: nil, mode: .literal, language: nil, engine: "parakeet",
                    applicationName: "Slack", applicationBundleID: nil, delivery: .verified),
                admittedGeneration: policy.generation, at: now)
        }
        let embedding = CountingEmbedding()
        let reader = AppDictationIntentReader(store: store, embedding: embedding)

        do {
            _ = try await SecreteoDictationSearchAction.search("report", limit: 10, reader: reader)
            XCTFail("an unshared history returns nothing")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .notShared)
        }
        let unsharedCalls = await embedding.calls
        XCTAssertEqual(unsharedCalls, 0, "an unshared search never reaches the model")

        _ = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, exposesToAgents: true, at: now)
        let found = try await SecreteoDictationSearchAction.search("  report ", limit: 10, reader: reader)
        let newest = try await SecreteoDictationSearchAction.search("", limit: 1, reader: reader)
        XCTAssertEqual(found, ["Send the report on Friday."])
        XCTAssertEqual(newest, ["No borres estas notas."])
    }

    func testSearchListsDictationsCloseInMeaningAfterTheWordMatches() async throws {
        let store = try DictationStore.inMemory()
        let now = Date()
        let policy = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: false, retentionDays: 30, exposesToAgents: true, at: now)
        let embedding = DictationFixtureEmbedding()
        for (offset, text) in ["Mail the summary today.", "Send the report on Friday.", "Buy bread."].enumerated() {
            let record = DictationRecord(
                id: DictationRecordID(), createdAt: now.addingTimeInterval(Double(offset)), duration: 1,
                text: text, originalText: nil, mode: .literal, language: nil, engine: "parakeet",
                applicationName: "Slack", applicationBundleID: nil, delivery: .verified)
            _ = try await store.recordDictation(record, admittedGeneration: policy.generation, at: now)
            _ = try await store.saveDictationEmbedding(
                .init(recordID: record.id, vector: try await embedding.embed(text)), profile: embedding.profile)
        }

        let hybrid = try await SecreteoDictationSearchAction.search(
            "report", limit: 10, reader: AppDictationIntentReader(store: store, embedding: embedding))
        let wordsOnly = try await SecreteoDictationSearchAction.search(
            "report", limit: 10, reader: AppDictationIntentReader(store: store))
        let capped = try await SecreteoDictationSearchAction.search(
            "report", limit: 1, reader: AppDictationIntentReader(store: store, embedding: embedding))

        XCTAssertEqual(hybrid, ["Send the report on Friday.", "Mail the summary today."])
        XCTAssertEqual(wordsOnly, ["Send the report on Friday."])
        XCTAssertEqual(capped, ["Send the report on Friday."], "word matches fill the limit first")
    }

    @MainActor
    func testASearchFromAShortcutReplacesOtherHistoryFilters() async throws {
        let model = DictationHistoryModel(store: try DictationStore.inMemory())
        await model.apply(DictationRecordFilter(applicationName: "Slack"))
        model.show(search: "report")
        XCTAssertEqual(model.filter, DictationRecordFilter(query: "report"))
    }

    @MainActor
    func testOpenDictationsSearchesAClosedOrAnAlreadyLoadedHistory() async throws {
        let previous = SecreteoAppIntentBridge.navigationHandler
        defer { SecreteoAppIntentBridge.navigationHandler = previous }
        let suite = ScratchDefaults("DictationIntentTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-seed-dictation-history", "-seed-dictation-history-records"],
            defaults: defaults)
        var opened = 0
        feature.installDictationNavigation { opened += 1 }

        SecreteoAppIntentBridge.requestNavigation(.dictations("informe"))
        XCTAssertEqual(feature.history.filter, DictationRecordFilter(query: "informe"), "searched when it loads")
        XCTAssertEqual(opened, 1)

        feature.history.show(search: "")
        await feature.loadDictationHistory()
        XCTAssertEqual(feature.history.records.count, 2)
        SecreteoAppIntentBridge.requestNavigation(.dictations("report"))
        let reloaded = await TestPolling.until {
            feature.history.records.map(\.text) == ["Send the report on Friday."]
        }
        XCTAssertTrue(reloaded, "an open window reloads with the new search")
        XCTAssertEqual(opened, 2)
    }

    @MainActor
    func testDictateTextNotReadyAndUnavailable() async {
        let previous = SecreteoAppIntentBridge.textDictationHandler
        defer { SecreteoAppIntentBridge.textDictationHandler = previous }

        SecreteoAppIntentBridge.textDictationHandler = nil
        do {
            _ = try await DictateTextIntent().perform()
            XCTFail("nil handler must throw notReady")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .notReady)
        }

        SecreteoAppIntentBridge.textDictationHandler = { throw SecreteoDictationIntentError.unavailable }
        do {
            _ = try await DictateTextIntent().perform()
            XCTFail("unavailable handler must throw unavailable")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .unavailable)
        }
    }

    @MainActor
    func testDictateTextRefusesWhenNotOwnerOrBusyOrRetryingOrInRecovery() async throws {
        let harness = DictationControllerHarness(text: "Send the report.")
        defer { harness.controller.cancel() }
        harness.controller.lastText.remember("Previous text.")

        var notOwner = harness.dependencies
        notOwner.admission = DictationAdmission(acquire: { _ in .failure(.notOwner) }, isEligible: { false })
        XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: notOwner), .notOwner)

        var off = harness.dependencies
        off.admission = DictationAdmission(acquire: { _ in .failure(.dictationOff) }, isEligible: { false })
        XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: off), .dictationOff)

        harness.controller.phase = .delivering
        XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: harness.dependencies), .busy)

        harness.controller.phase = .recovery(.ownershipChanged)
        harness.controller.recoveryText = "Saved recovery."
        XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: harness.dependencies), .busy)
        XCTAssertEqual(harness.controller.recoveryText, "Saved recovery.")

        harness.controller.phase = .idle
        harness.controller.recoveryText = ""
        harness.controller.isRetryingDelivery = true
        XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: harness.dependencies), .busy)
        harness.controller.isRetryingDelivery = false

        XCTAssertEqual(harness.loads, 0)
        XCTAssertEqual(harness.controller.lastText.current, "Previous text.")

        let suite = ScratchDefaults("DictationIntentTests-rewrite")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: defaults)
        feature.selectionRewrite.start(using: SelectionRewriteController.Dependencies(
            admission: .open,
            capture: {
                .success(CapturedSelection(
                    text: "Selected line.", applicationName: "Notes", revalidate: { nil },
                    destination: CapturedDictationDestination(name: "Notes", canRetry: false) { _ in .verified }))
            },
            polish: { _, _, _ in .kept(.failed) },
            recipes: { [] },
            protectedTerms: { [] },
            copyText: { _ in true }))
        let choosing = await TestPolling.until { feature.selectionRewrite.capturesInstruction }
        XCTAssertTrue(choosing)
        defer { feature.selectionRewrite.cancel() }

        do {
            _ = try await feature.performTextDictationIntent()
            XCTFail("active rewrite instruction capture must refuse dictateText")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .busy)
        }
    }

    @MainActor
    func testDictateTextRefusesSynchronouslyOnStartTOCTOU() async {
        let harness = DictationControllerHarness(text: "Ignored.")
        defer { harness.controller.cancel() }
        var calls = 0
        var toctou = harness.dependencies
        toctou.admission = DictationAdmission(
            acquire: { _ in
                calls += 1
                return calls == 1 ? .success(DictationLease()) : .failure(.notOwner)
            },
            isEligible: { true })

        let preflight = harness.controller.preflightTextDictationIntent(using: toctou)
        XCTAssertEqual(preflight, .accepted)
        do {
            _ = try await DictateTextIntentSession.run(on: harness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: toctou, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
            XCTFail("TOCTOU lease failure on start must throw synchronously")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .notOwner)
        }
        XCTAssertEqual(harness.loads, 0)
        XCTAssertEqual(harness.controller.phase, .idle)
        XCTAssertNil(harness.controller.activeSessionID)

        // TOCTOU readiness refusal for accessibility must not flash a permission-failure panel.
        var accessCalls = 0
        var accessToctou = harness.dependencies
        accessToctou.admission = DictationAdmission(
            acquire: { _ in
                accessCalls += 1
                return accessCalls == 1 ? .success(DictationLease()) : .failure(.unavailable(.notReady("accessibility")))
            },
            isEligible: { true })
        XCTAssertEqual(harness.controller.preflightTextDictationIntent(using: accessToctou), .accepted)
        do {
            _ = try await DictateTextIntentSession.run(on: harness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: accessToctou, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
            XCTFail("TOCTOU accessibility refusal must throw unavailable")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .unavailable)
        }
        XCTAssertEqual(harness.controller.phase, .idle, "headless refusal must not show accessibility failure UI")
        XCTAssertNil(harness.controller.activeSessionID)
    }

    @MainActor
    func testDictateTextReturnsCleanTextWithVocabularyWithoutSideEffects() async throws {
        let harness = DictationControllerHarness(text: "um send the report to sekretio via foo bar please")
        defer { harness.controller.cancel() }
        harness.set("Secreteo", forKey: DictationController.vocabularyKey)
        harness.set(
            DictationTextRules.encode([DictationReplacement(trigger: "foo bar", replacement: "BazQux")]),
            forKey: DictationController.replacementsKey)
        harness.set(true, forKey: DictationController.fillerFilterKey)
        harness.set(true, forKey: SpaceMuteSetting.defaultsKey)
        harness.controller.lastText.remember("Keep this Paste last.")

        var canInsertCalls = 0
        var historyCalls = 0
        var statsCalls = 0
        var copyCalls = 0
        var spaceMuteCalls = 0
        var capturedDestinationCanRetry: Bool?
        var modeChangeAllowedDuringSession: Bool?
        var base = harness.dependencies
        base.canInsert = { canInsertCalls += 1; return false }
        base.beginHistory = { historyCalls += 1; return nil }
        base.recordStats = { _ in statsCalls += 1 }
        base.copyText = { _ in copyCalls += 1; return true }
        base.makeSpaceMuteMonitor = { _ in spaceMuteCalls += 1; return nil }

        let task = Task { @MainActor in
            try await DictateTextIntentSession.run(on: harness.controller) { onReady, onText, onEnd in
                var deps = makeIntentTestDependencies(
                    base: base, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                let originalCapture = deps.captureDestination
                deps.captureDestination = {
                    let dest = originalCapture()
                    capturedDestinationCanRetry = dest.canRetry
                    return dest
                }
                return deps
            }
        }
        let heard = await TestPolling.until { !harness.controller.partialText.isEmpty }
        XCTAssertTrue(heard)
        modeChangeAllowedDuringSession = harness.controller.canChangeTextMode
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.finishAndInsert()

        let result = try await task.value
        XCTAssertTrue(result.contains("Secreteo"), "personal vocabulary must apply: \(result)")
        XCTAssertTrue(result.contains("BazQux"), "replacement rules must apply: \(result)")
        XCTAssertFalse(result.lowercased().contains("um "), "fillers must be cleaned: \(result)")
        XCTAssertEqual(modeChangeAllowedDuringSession, false)
        XCTAssertEqual(capturedDestinationCanRetry, false)
        XCTAssertEqual(harness.controller.phase, .idle)
        XCTAssertNil(harness.controller.activeSessionID)
        XCTAssertTrue(harness.controller.confirmedText.isEmpty)
        XCTAssertTrue(harness.controller.partialText.isEmpty)
        XCTAssertFalse(harness.controller.spaceMute.unavailable)
        XCTAssertEqual(harness.controller.lastText.current, "Keep this Paste last.")
        XCTAssertEqual(canInsertCalls, 0)
        XCTAssertEqual(historyCalls, 0)
        XCTAssertEqual(statsCalls, 0)
        XCTAssertEqual(copyCalls, 0)
        XCTAssertEqual(spaceMuteCalls, 0)
        XCTAssertTrue(harness.insertions.isEmpty, "must never paste into frontmost app")

        // Verify production dependency builder disables trigger arming for Space Mute.
        let suite = ScratchDefaults("DictationIntentTests-triggers")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: SpaceMuteSetting.defaultsKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: [], defaults: defaults)
        let built = feature.textDictationDependencies(
            from: feature.unroutedDependencies(), onListeningReady: {}, onText: { _ in }, onEnd: { _ in })
        XCTAssertFalse(built.triggersMayArm(), "text dictation must never arm Space Mute or mark it unavailable")
    }

    @MainActor
    func testDictateTextResolvesOnEmptyNoSpeechCancelFailureAndOwnershipLoss() async {
        // Empty
        do {
            let harness = DictationControllerHarness(text: "")
            defer { harness.controller.cancel() }
            let task = Task { @MainActor in
                try await DictateTextIntentSession.run(on: harness.controller) { onReady, onText, onEnd in
                    makeIntentTestDependencies(
                        base: harness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                }
            }
            let listening = await TestPolling.until { harness.controller.phase == .listening }
            XCTAssertTrue(listening)
            harness.now = harness.now.addingTimeInterval(1)
            harness.controller.finishAndInsert()
            _ = try await task.value
            XCTFail("empty transcript must throw noSpeech")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .noSpeech)
        }

        // Speech gate noSpeech
        let gateHarness = DictationControllerHarness(text: "Ghost words.")
        defer { gateHarness.controller.cancel() }
        gateHarness.controller.lastText.remember("Untouched.")
        do {
            var base = gateHarness.dependencies
            base.makeSpeechGate = { DictationSpeechGate { { _ in false } } }
            let task = Task { @MainActor in
                try await DictateTextIntentSession.run(on: gateHarness.controller) { onReady, onText, onEnd in
                    makeIntentTestDependencies(
                        base: base, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                }
            }
            let heard = await TestPolling.until { !gateHarness.controller.partialText.isEmpty }
            XCTAssertTrue(heard)
            gateHarness.now = gateHarness.now.addingTimeInterval(1)
            gateHarness.controller.finishAndInsert()
            _ = try await task.value
            XCTFail("speech gate rejection must throw noSpeech")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .noSpeech)
        }
        assertCleanIdle(gateHarness.controller, lastText: "Untouched.")

        // Cancel
        let cancelHarness = DictationControllerHarness(text: "Draft.")
        defer { cancelHarness.controller.cancel() }
        cancelHarness.controller.lastText.remember("Untouched.")
        do {
            let task = Task { @MainActor in
                try await DictateTextIntentSession.run(on: cancelHarness.controller) { onReady, onText, onEnd in
                    makeIntentTestDependencies(
                        base: cancelHarness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                }
            }
            let listening = await TestPolling.until { cancelHarness.controller.phase == .listening }
            XCTAssertTrue(listening)
            cancelHarness.controller.cancel()
            _ = try await task.value
            XCTFail("cancel must throw cancelled")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .cancelled)
        }
        assertCleanIdle(cancelHarness.controller, lastText: "Untouched.")

        // Failure
        let failHarness = DictationControllerHarness(text: "Draft.")
        defer { failHarness.controller.cancel() }
        failHarness.controller.lastText.remember("Untouched.")
        do {
            let task = Task { @MainActor in
                try await DictateTextIntentSession.run(on: failHarness.controller) { onReady, onText, onEnd in
                    makeIntentTestDependencies(
                        base: failHarness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                }
            }
            let heard = await TestPolling.until { !failHarness.controller.partialText.isEmpty }
            XCTAssertTrue(heard)
            if let id = failHarness.controller.activeSessionID {
                failHarness.controller.failSession(id: id, message: "boom", keepsWords: true)
            }
            _ = try await task.value
            XCTFail("failure must throw failed")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .failed)
        }
        assertCleanIdle(failHarness.controller, lastText: "Untouched.")

        // Mid-capture ownership loss (refuseDelivery)
        let midHarness = DictationControllerHarness(text: "Words.")
        defer { midHarness.controller.cancel() }
        midHarness.controller.lastText.remember("Untouched.")
        do {
            var valid = true
            var base = midHarness.dependencies
            base.admission = DictationAdmission(
                acquire: { _ in .success(DictationLease(revalidate: { valid })) }, isEligible: { true })
            let task = Task { @MainActor in
                try await DictateTextIntentSession.run(on: midHarness.controller) { onReady, onText, onEnd in
                    makeIntentTestDependencies(
                        base: base, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                }
            }
            let heard = await TestPolling.until { !midHarness.controller.partialText.isEmpty }
            XCTAssertTrue(heard)
            valid = false
            midHarness.now = midHarness.now.addingTimeInterval(1)
            midHarness.controller.finishAndInsert()
            _ = try await task.value
            XCTFail("ownership loss must throw notOwner")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .notOwner)
        }
        assertCleanIdle(midHarness.controller, lastText: "Untouched.")

        // Commit-time ownership loss (gate passes, dispatchesInsert fails)
        let commitHarness = DictationControllerHarness(text: "Commit words.")
        defer { commitHarness.controller.cancel() }
        commitHarness.controller.lastText.remember("Untouched.")
        var commitRevalidateCalls = 0
        var commitBase = commitHarness.dependencies
        commitBase.admission = DictationAdmission(
            acquire: { _ in
                .success(DictationLease(revalidate: {
                    commitRevalidateCalls += 1
                    return commitRevalidateCalls == 1
                }))
            },
            isEligible: { true })
        do {
            let task = Task { @MainActor in
                try await DictateTextIntentSession.run(on: commitHarness.controller) { onReady, onText, onEnd in
                    makeIntentTestDependencies(
                        base: commitBase, onListeningReady: onReady, onText: onText, onEnd: onEnd)
                }
            }
            let heard = await TestPolling.until { !commitHarness.controller.partialText.isEmpty }
            XCTAssertTrue(heard)
            commitHarness.now = commitHarness.now.addingTimeInterval(1)
            commitHarness.controller.finishAndInsert()
            _ = try await task.value
            XCTFail("commit-time ownership loss must throw notOwner")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .notOwner)
        }
        assertCleanIdle(commitHarness.controller, lastText: "Untouched.")
    }

    @MainActor
    func testDictateTextTaskCancellationAndToggleDuringPreparingVsListening() async throws {
        // Task cancellation stops the owned session cleanly
        let harness = DictationControllerHarness(text: "Long talk.")
        defer { harness.controller.cancel() }
        let task = Task { @MainActor in
            try await DictateTextIntentSession.run(on: harness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: harness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
        }
        let listening = await TestPolling.until { harness.controller.phase == .listening }
        XCTAssertTrue(listening)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancelled task must throw")
        } catch {
            XCTAssertTrue(
                (error as? SecreteoDictationIntentError) == .cancelled || error is CancellationError)
        }
        XCTAssertEqual(harness.controller.phase, .idle)

        // Stale task cancellation must not cancel a replacement session.
        let staleHarness = DictationControllerHarness(text: "Replacement.")
        defer { staleHarness.controller.cancel() }
        var firstOnEnd: (@MainActor (DictationInternalSessionEnd) -> Void)?
        var staleFirstID: UUID?
        let staleTask = Task { @MainActor in
            try await DictateTextIntentSession.run(on: staleHarness.controller) { onReady, onText, onEnd in
                firstOnEnd = onEnd
                return makeIntentTestDependencies(
                    base: staleHarness.dependencies, onListeningReady: onReady, onText: onText, onEnd: { _ in })
            }
        }
        let firstListening = await TestPolling.until { staleHarness.controller.phase == .listening }
        XCTAssertTrue(firstListening)
        staleFirstID = staleHarness.controller.activeSessionID
        staleHarness.controller.completeSession(id: staleFirstID!)
        let secondID = staleHarness.controller.start(using: staleHarness.dependencies)
        XCTAssertNotNil(secondID)
        XCTAssertNotEqual(secondID, staleFirstID)
        staleTask.cancel()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(staleHarness.controller.activeSessionID, secondID, "stale cancel must not touch replacement")
        firstOnEnd?(.cancelled)
        do {
            _ = try await staleTask.value
            XCTFail("stale cancelled task must throw")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .cancelled)
        }
        XCTAssertEqual(staleHarness.controller.activeSessionID, secondID)
        staleHarness.controller.cancel()

        // Toggle during listening finishes and returns text
        let listenHarness = DictationControllerHarness(text: "Hello world.")
        defer { listenHarness.controller.cancel() }
        let listenTask = Task { @MainActor in
            try await DictateTextIntentSession.run(on: listenHarness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: listenHarness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
        }
        let heard = await TestPolling.until { !listenHarness.controller.partialText.isEmpty }
        XCTAssertTrue(heard)
        listenHarness.now = listenHarness.now.addingTimeInterval(1)
        XCTAssertEqual(
            listenHarness.controller.performIntent(.toggle, using: listenHarness.dependencies), .accepted)
        let returned = try await listenTask.value
        XCTAssertEqual(returned, "Hello world.")

        // Toggle during preparing cancels and throws cancelled
        let prepGate = PreparationGate()
        defer { prepGate.release() }
        let prepHarness = DictationControllerHarness(text: "Never heard.")
        defer { prepHarness.controller.cancel() }
        var prepBase = prepHarness.dependencies
        prepBase.authorizeMicrophone = { await prepGate.wait(); return true }
        let prepTask = Task { @MainActor in
            try await DictateTextIntentSession.run(on: prepHarness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: prepBase, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
        }
        let preparing = await TestPolling.until { prepHarness.controller.phase == .preparing && prepGate.started }
        XCTAssertTrue(preparing)
        XCTAssertEqual(prepHarness.controller.performIntent(.toggle, using: prepBase), .accepted)
        prepGate.release()
        do {
            _ = try await prepTask.value
            XCTFail("toggle during preparing must cancel")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .cancelled)
        }
        XCTAssertEqual(prepHarness.controller.phase, .idle)
    }

    @MainActor
    func testDictateTextAutoStopsOnPauseAndRespectsColdModelLoad() async throws {
        // Auto-stop pause fires and delivers text
        let harness = DictationControllerHarness(text: "Paused here.")
        defer { harness.controller.cancel() }
        var pauseCallback: (@Sendable () -> Void)?
        var base = harness.dependencies
        base.makePauseDetector = { onPause in
            pauseCallback = onPause
            return DictationPauseDetector(pause: 0.1, load: { { _ in .silence } }, onPause: onPause)
        }
        let task = Task { @MainActor in
            try await DictateTextIntentSession.run(on: harness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: base, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
        }
        let heard = await TestPolling.until { !harness.controller.partialText.isEmpty }
        XCTAssertTrue(heard)
        harness.now = harness.now.addingTimeInterval(1)
        pauseCallback?()
        let result = try await task.value
        XCTAssertEqual(result, "Paused here.")

        // Cold model load must not start the no-speech timer before onListeningReady fires.
        let runtimeGate = PreparationGate()
        defer { runtimeGate.release() }
        let noSpeechGate = PreparationGate()
        defer { noSpeechGate.release() }
        let coldHarness = DictationControllerHarness(text: "After compile.")
        defer { coldHarness.controller.cancel() }
        var coldBase = coldHarness.dependencies
        let originalAcquire = coldBase.acquireRuntime
        coldBase.acquireRuntime = {
            await runtimeGate.wait()
            return try await originalAcquire()
        }
        let coldSession = DictateTextIntentSession(
            noSpeechTimeout: .seconds(15),
            maxCaptureTimeout: .seconds(60),
            drainTimeout: .seconds(5),
            waitForNoSpeech: { _ in await noSpeechGate.wait() },
            waitForMaxCapture: { _ in try await Task.sleep(for: .seconds(60)) },
            waitForDrain: { _ in try await Task.sleep(for: .seconds(5)) })
        let coldTask = Task { @MainActor in
            try await DictateTextIntentSession.run(
                on: coldHarness.controller, session: coldSession
            ) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: coldBase, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
        }
        let loading = await TestPolling.until { runtimeGate.started && coldHarness.controller.phase == .listening }
        XCTAssertTrue(loading)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(noSpeechGate.started, "no-speech timer must wait for onListeningReady")
        runtimeGate.release()
        let timerArmed = await TestPolling.until { noSpeechGate.started }
        XCTAssertTrue(timerArmed)
        let coldHeard = await TestPolling.until { !coldHarness.controller.partialText.isEmpty }
        XCTAssertTrue(coldHeard)
        coldHarness.now = coldHarness.now.addingTimeInterval(1)
        coldHarness.controller.finishAndInsert()
        let coldResult = try await coldTask.value
        XCTAssertEqual(coldResult, "After compile.")
    }

    @MainActor
    func testDictateTextEnforcesMaxCaptureAndStalledDrainDeadline() async {
        let harness = DictationControllerHarness(text: "Never ends.")
        defer { harness.controller.cancel() }
        let neverEnds = PreparationGate()
        defer { neverEnds.release() }
        let maxCaptureGate = PreparationGate()
        defer { maxCaptureGate.release() }
        let drainGate = PreparationGate()
        defer { drainGate.release() }
        var base = harness.dependencies
        base.acquireRuntime = {
            LiveTranscriptionRuntime(engine: StalledDrainEngine(release: neverEnds), lane: nil) {}
        }
        var listeningReady = false
        let session = DictateTextIntentSession(
            noSpeechTimeout: .seconds(15),
            maxCaptureTimeout: .seconds(60),
            drainTimeout: .seconds(5),
            waitForNoSpeech: { _ in try await Task.sleep(for: .seconds(15)) },
            waitForMaxCapture: { _ in await maxCaptureGate.wait() },
            waitForDrain: { _ in await drainGate.wait() })
        let runTask = Task { @MainActor in
            try await DictateTextIntentSession.run(
                on: harness.controller, session: session
            ) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: base,
                    onListeningReady: {
                        listeningReady = true
                        onReady()
                    },
                    onText: onText,
                    onEnd: onEnd)
            }
        }
        let ready = await TestPolling.until {
            listeningReady && harness.controller.phase == .listening && maxCaptureGate.started
        }
        XCTAssertTrue(ready)
        harness.now = harness.now.addingTimeInterval(1)
        maxCaptureGate.release()
        let stalled = await TestPolling.until { neverEnds.started && drainGate.started }
        XCTAssertTrue(stalled, "max-capture must stop the stream and arm the bounded drain timer")
        if !stalled {
            neverEnds.release()
            maxCaptureGate.release()
            drainGate.release()
            harness.controller.cancel()
            return
        }
        drainGate.release()
        do {
            _ = try await runTask.value
            XCTFail("stalled drain must throw timedOut")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .timedOut)
        }
        XCTAssertEqual(harness.controller.phase, .idle)
        XCTAssertNil(harness.controller.activeSessionID)
        XCTAssertTrue(harness.controller.confirmedText.isEmpty)
        XCTAssertTrue(harness.controller.partialText.isEmpty)
    }

    @MainActor
    func testDictateTextSleepAndIdleTimeout() async {
        // System sleep mid-capture resolves with cancelled and leaves no recovery UI
        let sleepHarness = DictationControllerHarness(text: "Interrupted words.")
        sleepHarness.controller.lastText.remember("Before sleep.")
        let sleepTask = Task { @MainActor in
            try await DictateTextIntentSession.run(on: sleepHarness.controller) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: sleepHarness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
        }
        let sleepingReady = await TestPolling.until { !sleepHarness.controller.partialText.isEmpty }
        XCTAssertTrue(sleepingReady)
        sleepHarness.controller.lastText.onSystemSleep?()
        do {
            _ = try await sleepTask.value
            XCTFail("sleep mid-capture must throw cancelled")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .cancelled)
        }
        XCTAssertEqual(sleepHarness.controller.phase, .idle)
        XCTAssertTrue(sleepHarness.controller.recoveryText.isEmpty)
        XCTAssertEqual(sleepHarness.controller.lastText.current, "Before sleep.")

        // Idle timeout expiry after onListeningReady resolves with noSpeech (drained empty)
        let idleHarness = DictationControllerHarness(text: "")
        var ready = false
        let idleSession = DictateTextIntentSession(
            noSpeechTimeout: .milliseconds(50),
            maxCaptureTimeout: .seconds(5),
            drainTimeout: .seconds(2))
        do {
            _ = try await DictateTextIntentSession.run(
                on: idleHarness.controller, session: idleSession
            ) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: idleHarness.dependencies,
                    onListeningReady: {
                        ready = true
                        idleHarness.now = idleHarness.now.addingTimeInterval(1)
                        onReady()
                    },
                    onText: onText,
                    onEnd: onEnd)
            }
            XCTFail("idle timeout must throw noSpeech")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .noSpeech)
        }
        XCTAssertTrue(ready)
        XCTAssertEqual(idleHarness.controller.phase, .idle)

        // Idle timeout expiry with early stop (falls through to cancel) still throws noSpeech
        let earlyHarness = DictationControllerHarness(text: "")
        let earlySession = DictateTextIntentSession(
            noSpeechTimeout: .milliseconds(50),
            maxCaptureTimeout: .seconds(5),
            drainTimeout: .seconds(2))
        do {
            _ = try await DictateTextIntentSession.run(
                on: earlyHarness.controller, session: earlySession
            ) { onReady, onText, onEnd in
                makeIntentTestDependencies(
                    base: earlyHarness.dependencies, onListeningReady: onReady, onText: onText, onEnd: onEnd)
            }
            XCTFail("early-stop idle timeout must throw noSpeech")
        } catch {
            XCTAssertEqual(error as? SecreteoDictationIntentError, .noSpeech)
        }
        XCTAssertEqual(earlyHarness.controller.phase, .idle)
    }
}

@MainActor
private func assertCleanIdle(
    _ controller: DictationController, lastText: String, file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertEqual(controller.phase, .idle, file: file, line: line)
    XCTAssertNil(controller.activeSessionID, file: file, line: line)
    XCTAssertTrue(controller.recoveryText.isEmpty, file: file, line: line)
    XCTAssertTrue(controller.confirmedText.isEmpty, file: file, line: line)
    XCTAssertTrue(controller.partialText.isEmpty, file: file, line: line)
    XCTAssertEqual(controller.lastText.current, lastText, file: file, line: line)
}

@MainActor
private func makeIntentTestDependencies(
    base: DictationSessionDependencies,
    onListeningReady: @escaping @MainActor () -> Void,
    onText: @escaping @MainActor (String) -> Void,
    onEnd: @escaping @MainActor (DictationInternalSessionEnd) -> Void
) -> DictationSessionDependencies {
    var deps = base
    deps.canInsert = { true }
    deps.captureDestination = {
        CapturedDictationDestination(name: "Shortcuts dictation", canRetry: false) { text in
            onText(text)
            return .verified
        }
    }
    deps.locatePanelAnchor = { nil }
    deps.beginHistory = { nil }
    deps.recordStats = { _ in }
    deps.textModeOverride = .clean
    deps.deliversInternally = true
    deps.keepsRecoveryOnHandoff = false
    deps.polishDictation = { _, _, _, _, _ in .kept(.failed) }
    deps.translateDictation = { _, _, _ in .kept(.unsupported) }
    deps.triggersMayArm = { false }
    deps.makeSpaceMuteMonitor = { _ in nil }
    deps.onListeningReady = onListeningReady
    deps.onInternalSessionEnded = onEnd
    return deps
}

private struct StalledDrainEngine: TranscriptionEngine {
    let release: PreparationGate
    let descriptor = EngineDescriptor(
        id: "stalled-drain", displayName: "Stalled", realTimeFactor: 0,
        runsOnDevice: true, approximateMemoryMB: 0)

    func transcribe(
        _ audio: AsyncStream<AudioChunk>, hints: TranscriptionHints
    ) -> AsyncThrowingStream<TranscriptSegment, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: TranscriptSegment.self)
        let task = Task {
            for await _ in audio {}
            await release.wait()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

private actor CountingEmbedding: DictationTextEmbedding {
    nonisolated let profile = "counting"
    private(set) var calls = 0

    func isReady() -> Bool { true }

    func embed(_ text: String) throws -> [Float] {
        calls += 1
        return [1, 0]
    }
}
