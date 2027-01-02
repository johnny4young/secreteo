import Foundation
import DictationKit
import LiveSpeech
import SpeechCore
import Testing

@testable import DictationSession

@Suite(.serialized, .exclusiveArgumentDomain, .timeLimit(.minutes(1)))
@MainActor
struct DictationCorrectionDeliveryTests {
    private func dependencies(
        _ harness: DictationControllerHarness, receiver: DictationFixtureReceiver
    ) -> DictationSessionDependencies {
        // The suite's own domain: other harnesses reset the process-wide argument domain.
        harness.defaults.set(true, forKey: DictationCorrections.defaultsKey)
        var dependencies = harness.dependencies
        dependencies.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = { receiver.last }
            return destination
        }
        return dependencies
    }

    private func dictate(_ harness: DictationControllerHarness, _ dependencies: DictationSessionDependencies) async throws {
        harness.controller.toggle(using: dependencies)
        try await eventually { harness.controller.partialText == harness.text }
        harness.now = harness.now.addingTimeInterval(1)
        harness.controller.toggle(using: dependencies)
        try await eventually { !harness.controller.isActive }
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        _ = await TestPolling.until(condition)
        try #require(condition())
    }

    @Test
    func aSpokenCorrectionEditsOnlyTheLastInsertion() async throws {
        let receiver = DictationFixtureReceiver()
        _ = receiver.insert("Earlier text. ")
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        #expect(receiver.text == "Earlier text. ship it on friday")
        let command = DictationControllerHarness(text: "um change friday to monday", controller: first.controller)
        try await dictate(command, dependencies(command, receiver: receiver))
        #expect(receiver.text == "Earlier text. ship it on monday")
        #expect(command.measurements.map(\.outcome) == [.dispatchReported], "A correction closes its own receipt")
        #expect(first.controller.correctionSummary == "Changed “friday” to “monday”.")
        #expect(first.controller.lastText.current == "ship it on monday")
    }


    @Test
    func aTerminalNeverGetsTheWordsDeletedFromAList() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "First, git push, second, call Luis")
        defer { first.controller.cancel() }
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(first, dependencies(first, receiver: receiver))
        #expect(receiver.text == "- Git push\n- Call Luis")
        let command = DictationControllerHarness(text: "delete git push", controller: first.controller)
        command.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        var routed = dependencies(command, receiver: receiver)
        try await dictate(command, routed)
        #expect(receiver.text.contains("Git push") == false)

        var pasted: [String] = []
        routed.captureDestination = {
            CapturedDictationDestination(name: "Terminal", bundleIdentifier: "com.apple.Terminal", canRetry: true) {
                pasted.append($0)
                return .dispatched
            }
        }
        #expect(first.controller.pasteLastDictation(using: routed))
        try await eventually { !pasted.isEmpty }
        #expect(pasted == ["Call Luis"])
    }

    @Test(arguments: [
        (
            "Release plan for friday", "change friday to first, run git push, second, call Luis",
            "Release plan for first, run git push, second, call Luis",
            "Release plan for first, run git push, second, call Luis"
        ),
        (
            "El plan es descansar", "cambia descansar por primero, borrar la rama, segundo, avisar a Luis",
            "El plan es primero, borrar la rama, segundo, avisar a Luis",
            "El plan es primero, borrar la rama, segundo, avisar a Luis"
        ),
        (
            "First, pay rent, second, call Luis", "change rent to first, water, second, power",
            "- Pay first, water, second, power\n- Call Luis", "Pay first, water, second, power, Call Luis"
        )
    ])
    func aCorrectionNeverWritesAListOfItsOwn(
        _ spoken: String, _ correction: String, _ written: String, _ inTerminal: String
    ) async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: spoken)
        defer { first.controller.cancel() }
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(first, dependencies(first, receiver: receiver))
        let command = DictationControllerHarness(text: correction, controller: first.controller)
        command.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        var routed = dependencies(command, receiver: receiver)
        try await dictate(command, routed)
        #expect(receiver.text == written)

        var pasted: [String] = []
        routed.captureDestination = {
            CapturedDictationDestination(name: "Terminal", bundleIdentifier: "com.apple.Terminal", canRetry: true) {
                pasted.append($0)
                return .dispatched
            }
        }
        #expect(first.controller.pasteLastDictation(using: routed))
        try await eventually { !pasted.isEmpty }
        #expect(pasted == [inTerminal])
    }

    @Test
    func aPracticeSessionNeverEditsAnotherAppsInsertion() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        let practice = DictationPracticeField()
        practice.show(UUID(), isKey: true)
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)

        try await dictate(command, practice.route(dependencies(command, receiver: receiver), appIsActive: true))

        #expect(receiver.text == "ship it on friday")
        #expect(practice.text == "change friday to monday")
    }

    @Test
    func aCorrectionIsLearnedOnlyWhenChosenAndAppliesToTheNextDictation() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        try await dictate(command, dependencies(command, receiver: receiver))
        let offered = try #require(first.controller.learnableCorrection)
        #expect(offered.rule == DictationReplacement(trigger: "friday", replacement: "monday"))
        #expect(command.defaults.string(forKey: DictationController.replacementsKey) == nil)
        first.controller.learnCorrection()
        #expect(first.controller.learnableCorrection == nil)
        #expect(first.controller.correctionSummary == "From now on, “friday” is written “monday”.")
        let rules = DictationTextRules.decode(
            replacements: command.defaults.string(forKey: DictationController.replacementsKey) ?? "")
        #expect(rules == [DictationReplacement(trigger: "friday", replacement: "monday")])
        let next = DictationControllerHarness(text: "see you friday", controller: first.controller)
        var learned = dependencies(next, receiver: receiver)
        learned.defaults = command.defaults
        try await dictate(next, learned)
        #expect(receiver.text.hasSuffix("see you monday"))
    }

    @Test
    func deletionsAndKnownRulesAreNotOffered() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday please")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        let deletion = DictationControllerHarness(text: "delete please", controller: first.controller)
        try await dictate(deletion, dependencies(deletion, receiver: receiver))
        #expect(first.controller.correctionSummary == "Deleted “please”.")
        #expect(first.controller.learnableCorrection == nil)
        let known = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        known.defaults.set(
            DictationTextRules.encode([DictationReplacement(trigger: "friday", replacement: "monday")]),
            forKey: DictationController.replacementsKey)
        try await dictate(known, dependencies(known, receiver: receiver))
        #expect(first.controller.correctionSummary == "Changed “friday” to “monday”.")
        #expect(first.controller.learnableCorrection == nil)
    }

    @Test
    func withCorrectionsOffTheCommandIsPastedAsText() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        var off = dependencies(command, receiver: receiver)
        command.defaults.set(false, forKey: DictationCorrections.defaultsKey)
        off.defaults = command.defaults
        try await dictate(command, off)
        #expect(receiver.text.hasSuffix("change friday to monday"))
    }

    @Test
    func aCorrectionPhraseIsPastedAsTextIntoATerminal() async throws {
        let receiver = DictationFixtureReceiver()
        func terminal(_ harness: DictationControllerHarness) -> DictationSessionDependencies {
            var dependencies = dependencies(harness, receiver: receiver)
            dependencies.captureDestination = {
                var destination = CapturedDictationDestination(name: "Terminal", canRetry: true) {
                    receiver.insert($0) == .verified ? .dispatched : .refused(.eventUnavailable)
                }
                destination.bundleIdentifier = "com.apple.Terminal"
                return destination
            }
            return dependencies
        }
        let first = DictationControllerHarness(text: "rename the button title")
        defer { first.controller.cancel() }
        try await dictate(first, terminal(first))
        let prompt = DictationControllerHarness(text: "change title to save", controller: first.controller)
        try await dictate(prompt, terminal(prompt))
        #expect(receiver.text.hasSuffix("change title to save"))
    }

    @Test
    func aPhraseThatOnlyLooksLikeACommandIsPasted() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        let ordinary = DictationControllerHarness(text: "change of plans to monday", controller: first.controller)
        try await dictate(ordinary, dependencies(ordinary, receiver: receiver))
        #expect(receiver.text.hasSuffix("change of plans to monday"))
        #expect(first.controller.correctionSummary == nil)
    }

    @Test
    func aChangedFieldIsNeverCorrectedAndTheCommandIsNotPasted() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        var changed = dependencies(first, receiver: receiver)
        changed.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            // The user typed over the insertion after Secreteo pasted it.
            destination.lastInsertion = {
                DictationInsertion(
                    text: "ship it on friday", insertedAt: Date(), isIntact: { false },
                    edit: { _, _ in
                        Issue.record("A changed field must never be edited")
                        return nil
                    })
            }
            return destination
        }
        try await dictate(first, changed)
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        let beforeCommand = receiver.text
        command.controller.toggle(using: dependencies(command, receiver: receiver))
        try await eventually { command.controller.partialText == command.text }
        command.now = command.now.addingTimeInterval(1)
        command.controller.toggle(using: dependencies(command, receiver: receiver))
        try await eventually {
            if case .failed = command.controller.phase { return true }
            return false
        }
        #expect(receiver.text == beforeCommand)
    }

    enum Refusal { case submitted, changedByUser, rejectedByField }

    @Test(arguments: [Refusal.submitted, .changedByUser, .rejectedByField])
    func aRefusedCorrectionKeepsItsWordsForCopyOnly(_ refusal: Refusal) async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        var attemptedEdits = 0
        var earlier = dependencies(first, receiver: receiver)
        earlier.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            // Return leaves nothing recorded.
            destination.lastInsertion = {
                refusal == .submitted ? nil : DictationInsertion(
                    text: "ship it on friday", insertedAt: first.now, isIntact: { refusal == .rejectedByField },
                    edit: { _, _ in
                        attemptedEdits += 1
                        return nil
                    })
            }
            return destination
        }
        try await dictate(first, earlier)
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        var copied: [String] = []
        var correcting = dependencies(command, receiver: receiver)
        correcting.copyText = { copied.append($0); return true }
        try await dictate(command, correcting)
        guard case .failed = command.controller.phase else {
            Issue.record("Expected a refusal, got \(command.controller.phase)")
            return
        }
        #expect(attemptedEdits == (refusal == .rejectedByField ? 1 : 0))
        #expect(receiver.text == "ship it on friday", "The phrase is never delivered as text")
        #expect(command.controller.recoveryText == "change friday to monday")
        #expect(!command.controller.canRetryDelivery)
        #expect(command.controller.lastText.current == "ship it on friday")
        command.controller.copyPendingText()
        #expect(copied == ["change friday to monday"])

        #expect(!command.controller.pasteLastDictation(using: correcting), "Paste last would lose the phrase")
        #expect(command.controller.performIntent(.pasteLast, using: correcting) == .wordsWaiting)
        #expect(command.controller.recoveryText == "change friday to monday")
        command.controller.cancel()
        #expect(command.controller.pasteLastDictation(using: correcting))
    }

    @Test
    func postPasteEditLearningOffersAndSavesReplacementWhenEnabled() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "deploy fase api today")
        defer { first.controller.cancel() }
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        first.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        var observedDelays: [Duration] = []
        var editedSpan: String? = "deploy FastAPI today"
        var armed: [Bool] = []
        var deps = dependencies(first, receiver: receiver)
        deps.waitForEditLearning = { delay in observedDelays.append(delay) }
        deps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.armEditAnchors = { armed.append($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: first.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { editedSpan })
            }
            return destination
        }

        try await dictate(first, deps)
        try await eventually { first.controller.learnableCorrection != nil }

        #expect(observedDelays == [DictationEditLearning.observationDelay, DictationEditLearning.settleDelay])
        #expect(armed == [true])
        #expect(first.controller.learnableCorrection?.rule
            == DictationReplacement(trigger: "fase api", replacement: "FastAPI"))
        #expect(first.controller.correctionSummary == "Changed “fase api” to “FastAPI”.")

        first.controller.learnCorrection()
        #expect(first.controller.learnableCorrection == nil)
        let saved = DictationTextRules.decode(
            replacements: first.defaults.string(forKey: DictationController.replacementsKey) ?? "")
        #expect(saved == [DictationReplacement(trigger: "fase api", replacement: "FastAPI")])
        #expect(DictationVocabularyNormalizer.parse(
            first.defaults.string(forKey: DictationController.vocabularyKey) ?? "") == ["FastAPI"])

        editedSpan = nil
        let next = DictationControllerHarness(text: "ship fase api now", controller: first.controller)
        var nextDeps = dependencies(next, receiver: receiver)
        nextDeps.defaults = first.defaults
        try await dictate(next, nextDeps)
        #expect(receiver.text.hasSuffix("ship FastAPI now"))
    }

    @Test
    func postPasteEditLearningStaysSilentInLiteralModeWhenOptedOutOrCancelled() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "deploy fase api today")
        defer { first.controller.cancel() }
        var readCalled = false
        var armed: [Bool] = []
        var baseDeps = dependencies(first, receiver: receiver)
        baseDeps.waitForEditLearning = { _ in }
        baseDeps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.armEditAnchors = { armed.append($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: first.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { readCalled = true; return "deploy FastAPI today" })
            }
            return destination
        }

        // Literal mode with toggle ON must never observe or offer replacements.
        first.defaults.set(DictationTextMode.literal.rawValue, forKey: DictationTextPreferences.modeKey)
        first.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        try await dictate(first, baseDeps)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!readCalled)
        #expect(armed == [false], "Literal mode never reads the text around the paste")
        #expect(first.controller.learnableCorrection == nil)

        // Clean mode with toggle turned OFF mid-delay must never call readEditedSpan.
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        var midOptOutDeps = baseDeps
        midOptOutDeps.waitForEditLearning = { _ in
            first.defaults.set(false, forKey: DictationEditLearning.defaultsKey)
        }
        try await dictate(first, midOptOutDeps)
        try await Task.sleep(for: .milliseconds(30))
        #expect(!readCalled)
        #expect(first.controller.learnableCorrection == nil)

        // Clean mode cancelled before delay ends must never call readEditedSpan.
        first.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        var cancelDeps = baseDeps
        cancelDeps.waitForEditLearning = { _ in try await Task.sleep(for: .seconds(10)) }
        try await dictate(first, cancelDeps)
        first.controller.cancel()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!readCalled)
        #expect(first.controller.learnableCorrection == nil)
    }

    @Test
    func spanAnchorsEnforceSecurityBoundariesSurrogatesAndWhitespaceSafety() {
        var buffer = "Hi 📝 prefix: deploy fase api now. trailing!" as NSString
        let range = buffer.range(of: "deploy fase api now.")
        var refusal: DictationDeliveryOutcome.Refusal?
        let readback = DictationTextReadback(
            position: { DictationTextReadback.Position(selection: NSRange(location: range.location + range.length, length: 0), characterCount: buffer.length) },
            string: { span in
                guard span.location >= 0, span.length >= 0, span.location + span.length <= buffer.length else { return nil }
                return buffer.substring(with: span)
            })

        // Fails closed when field becomes secure before capture.
        refusal = .secureField
        #expect(DictationInsertion.SpanAnchors.capture(
            range: range, readback: readback, validate: { refusal }) == nil)

        // Captures cleanly, handles boundary edit inside span, and fails closed when field turns secure.
        refusal = nil
        let anchors = DictationInsertion.SpanAnchors.capture(
            range: range, readback: readback, validate: { refusal })
        #expect(anchors != nil)

        buffer = "Hi 📝 prefix: deploy FastAPI now. trailing!" as NSString
        let holds: (NSRange, String) -> Bool = { span, expected in
            readback.string(span).map { $0.utf16.elementsEqual(expected.utf16) } ?? false
        }
        #expect(anchors?.readEditedSpan(
            range: range, originalText: "deploy fase api now.", readback: readback,
            validate: { refusal }, holds: holds) == "deploy FastAPI now.")

        refusal = .secureField
        #expect(anchors?.readEditedSpan(
            range: range, originalText: "deploy fase api now.", readback: readback,
            validate: { refusal }, holds: holds) == nil)
    }

    @Test
    func postPasteEditLearningWaitsForTheFixToSettle() async throws {
        let receiver = DictationFixtureReceiver()
        let harness = DictationControllerHarness(text: "deploy fase api today")
        defer { harness.controller.cancel() }
        harness.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        var reads = ["deploy Fas today", "deploy FastAPI today"]
        var deps = dependencies(harness, receiver: receiver)
        deps.waitForEditLearning = { _ in }
        deps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: harness.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { reads.isEmpty ? nil : reads.removeFirst() })
            }
            return destination
        }

        try await dictate(harness, deps)
        try await eventually { reads.isEmpty }
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.controller.learnableCorrection == nil, "A half-typed fix is never offered")
    }

    @Test
    func postPasteEditLearningSkipsTranslatedText() async throws {
        let receiver = DictationFixtureReceiver()
        let harness = DictationControllerHarness(text: "desplegar fase api hoy")
        defer { harness.controller.cancel() }
        harness.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.defaults.set(DictationTranslationTarget.english.rawValue, forKey: DictationTextPreferences.translationKey)
        harness.defaults.set("es", forKey: DictationController.languageKey)
        harness.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        var readCalled = false
        var armed: [Bool] = []
        var deps = dependencies(harness, receiver: receiver)
        deps.waitForEditLearning = { _ in }
        deps.translateDictation = { _, _, _ in .translated("deploy phase api today") }
        deps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.armEditAnchors = { armed.append($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy phase api today", insertedAt: harness.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { readCalled = true; return "deploy FastAPI today" })
            }
            return destination
        }

        try await dictate(harness, deps)
        try await eventually { receiver.text.hasSuffix("deploy phase api today") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(armed == [false], "Rules never see the translation, so it cannot teach one")
        #expect(!readCalled)
        #expect(harness.controller.learnableCorrection == nil)
    }

    @Test
    func spanAnchorsWithoutSurroundingTextRejectARetypedField() {
        var buffer = "Kubernetes deploy done" as NSString
        let range = NSRange(location: 0, length: buffer.length)
        let readback = DictationTextReadback(
            position: { DictationTextReadback.Position(selection: NSRange(location: buffer.length, length: 0), characterCount: buffer.length) },
            string: { span in
                guard span.location >= 0, span.length >= 0, span.location + span.length <= buffer.length else { return nil }
                return buffer.substring(with: span)
            })
        let holds: (NSRange, String) -> Bool = { span, expected in
            readback.string(span).map { $0.utf16.elementsEqual(expected.utf16) } ?? false
        }
        let anchors = DictationInsertion.SpanAnchors.capture(range: range, readback: readback, validate: { nil })
        #expect(anchors?.prefixLength == 0 && anchors?.suffixLength == 0)

        buffer = "Kubernetes deploy done"
        #expect(anchors?.readEditedSpan(
            range: range, originalText: "Kubernetes deploy done", readback: readback,
            validate: { nil }, holds: holds) == "Kubernetes deploy done", "Untouched is not unreadable")

        buffer = "ok thanks team"
        #expect(anchors?.readEditedSpan(
            range: range, originalText: "Kubernetes deploy done", readback: readback,
            validate: { nil }, holds: holds) == nil, "A sent message and a new one share no word")

        buffer = "Kubernetes deploy finished"
        #expect(anchors?.readEditedSpan(
            range: range, originalText: "Kubernetes deploy done", readback: readback,
            validate: { nil }, holds: holds) == "Kubernetes deploy finished")
    }

    @Test
    func featureLearnReplacementAndVocabularyDeduplicateCleanly() throws {
        let suite = ScratchDefaults("DictationEditLearningFeatureTests")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set("FastAPI, fastapi, Secreteo", forKey: DictationController.vocabularyKey)
        let feature = try DictationFeature(usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults)

        #expect(feature.customVocabularyTerms == ["FastAPI", "Secreteo"])
        #expect(feature.canLearnReplacement(heard: "fase API", as: "FastAPI"))
        #expect(feature.learnReplacement(heard: "fase API", as: "FastAPI"))
        #expect(!feature.canLearnReplacement(heard: "fase API", as: "FastAPI"))
        #expect(!feature.learnReplacement(heard: "fase API", as: "FastAPI"))
        #expect(!feature.learnReplacement(heard: "same", as: "same"))
        let saved = DictationTextRules.decode(
            replacements: defaults.string(forKey: DictationController.replacementsKey) ?? "")
        #expect(saved == [DictationReplacement(trigger: "fase API", replacement: "FastAPI")])

        // Learning a new accent term from History also adds it to Personal Vocabulary; snippets stay out.
        #expect(feature.learnReplacement(heard: "no JS", as: "Node.js"))
        #expect(feature.learnReplacement(heard: "my sig", as: "Best regards"))
        #expect(feature.customVocabularyTerms == ["FastAPI", "Secreteo", "Node.js"])
    }

    @Test
    func postPasteEditLearningCatchesLaterAndSettlingEditsAcrossCheckpoints() async throws {
        let receiver = DictationFixtureReceiver()
        let harness = DictationControllerHarness(text: "deploy fase api today")
        defer { harness.controller.cancel() }
        harness.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        // Checkpoint 1: unchanged -> Checkpoint 2: mid-typing -> Checkpoint 3: settled fix.
        var reads = [
            "deploy fase api today",
            "deploy Fas today",
            "deploy Fast today",
            "deploy FastAPI today",
            "deploy FastAPI today"
        ]
        var observedDelays: [Duration] = []
        var deps = dependencies(harness, receiver: receiver)
        deps.waitForEditLearning = { delay in observedDelays.append(delay) }
        deps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: harness.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { reads.isEmpty ? nil : reads.removeFirst() })
            }
            return destination
        }

        try await dictate(harness, deps)
        try await eventually { harness.controller.learnableCorrection != nil }

        #expect(observedDelays == [
            DictationEditLearning.observationDelays[0],
            DictationEditLearning.observationDelays[1],
            DictationEditLearning.settleDelay,
            DictationEditLearning.observationDelays[2],
            DictationEditLearning.settleDelay
        ])
        #expect(harness.controller.learnableCorrection?.rule
            == DictationReplacement(trigger: "fase api", replacement: "FastAPI"))
    }

    @Test
    func spokenCorrectionMatchesPausedTargetAndNormalizesReplacementWithVocabulary() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "Desplegar fases. PI hoy.")
        defer { first.controller.cancel() }
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        first.defaults.set("FastAPI, Node.js", forKey: DictationController.vocabularyKey)
        try await dictate(first, dependencies(first, receiver: receiver))
        #expect(receiver.text == "Desplegar fases. PI hoy.")

        let command = DictationControllerHarness(
            text: "cambia fases PI por fast api", controller: first.controller)
        var cmdDeps = dependencies(command, receiver: receiver)
        cmdDeps.defaults = first.defaults
        command.controller.toggle(using: cmdDeps)
        try await eventually { command.controller.partialText == command.text }
        command.now = command.now.addingTimeInterval(1)
        command.controller.toggle(using: cmdDeps)
        try await eventually { receiver.text == "Desplegar FastAPI hoy." }
        #expect(command.controller.learnableCorrection?.rule
            == DictationReplacement(trigger: "fases PI", replacement: "FastAPI"))
    }

    @Test
    func spokenCorrectionThatUndoesAReplacementKeepsTheSpokenWord() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "I met jason today.")
        defer { first.controller.cancel() }
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        first.defaults.set(
            DictationTextRules.encode([DictationReplacement(trigger: "jason", replacement: "JSON")]),
            forKey: DictationController.replacementsKey)
        try await dictate(first, dependencies(first, receiver: receiver))
        #expect(receiver.text == "I met JSON today.")

        let command = DictationControllerHarness(text: "change JSON to Jason", controller: first.controller)
        var cmdDeps = dependencies(command, receiver: receiver)
        cmdDeps.defaults = first.defaults
        command.controller.toggle(using: cmdDeps)
        try await eventually { command.controller.partialText == command.text }
        command.now = command.now.addingTimeInterval(1)
        command.controller.toggle(using: cmdDeps)
        try await eventually { receiver.text == "I met Jason today." }
    }

    @Test
    func postPasteEditLearningSurvivesDeletePauseAbortsOnEmptyAndRespectsCancel() async throws {
        let receiver = DictationFixtureReceiver()
        let harness = DictationControllerHarness(text: "deploy fase api today")
        defer { harness.controller.cancel() }
        harness.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        // Checkpoint 1: user deleted "fase api" and paused -> Checkpoint 2: typed "FastAPI" and settled.
        var reads = [
            "deploy today",
            "deploy today",
            "deploy FastAPI today",
            "deploy FastAPI today"
        ]
        var deps = dependencies(harness, receiver: receiver)
        deps.waitForEditLearning = { _ in }
        deps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: harness.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { reads.isEmpty ? nil : reads.removeFirst() })
            }
            return destination
        }
        try await dictate(harness, deps)
        try await eventually { harness.controller.learnableCorrection != nil }
        #expect(harness.controller.learnableCorrection?.rule
            == DictationReplacement(trigger: "fase api", replacement: "FastAPI"))

        // Empty composer at checkpoint 1 (user submitted the message) stops observing immediately.
        var emptyReads = ["", "Winter2026", "Winter2026"]
        let second = DictationControllerHarness(text: "deploy")
        defer { second.controller.cancel() }
        second.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        second.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        var emptyDeps = dependencies(second, receiver: receiver)
        emptyDeps.waitForEditLearning = { _ in }
        emptyDeps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy", insertedAt: second.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { emptyReads.isEmpty ? nil : emptyReads.removeFirst() })
            }
            return destination
        }
        try await dictate(second, emptyDeps)
        try await Task.sleep(for: .milliseconds(30))
        #expect(second.controller.learnableCorrection == nil)
        #expect(emptyReads == ["Winter2026", "Winter2026"], "Cleared field must stop before reading later text")

        // Cancelling mid-checkpoint with a non-throwing wait never offers a stale correction.
        let third = DictationControllerHarness(text: "deploy fase api today")
        defer { third.controller.cancel() }
        third.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        third.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        var thirdDeps = dependencies(third, receiver: receiver)
        thirdDeps.waitForEditLearning = { _ in
            third.controller.cancelEditLearning()
        }
        thirdDeps.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: third.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { "deploy FastAPI today" })
            }
            return destination
        }
        try await dictate(third, thirdDeps)
        try await Task.sleep(for: .milliseconds(30))
        #expect(third.controller.learnableCorrection == nil)
    }

    @Test
    func anUnreadableListIsNeverLearnedInto() async throws {
        let unreadable = #"[{"trigger":"a","replacement":"b"},{"trigger":"c"}]"#
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        first.defaults.set(unreadable, forKey: DictationController.replacementsKey)
        try await dictate(first, dependencies(first, receiver: receiver))
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        var commandDependencies = dependencies(command, receiver: receiver)
        commandDependencies.defaults = first.defaults
        try await dictate(command, commandDependencies)
        #expect(first.controller.learnableCorrection == nil)

        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: first.defaults)
        #expect(!feature.canLearnReplacement(heard: "fase api", as: "FastAPI"))
        #expect(!feature.learnReplacement(heard: "fase api", as: "FastAPI"))
        #expect(first.defaults.string(forKey: DictationController.replacementsKey) == unreadable)
        #expect(first.defaults.object(forKey: DictationController.vocabularyKey) == nil)
    }

    @Test
    func aPastedEditIsNotOfferedForAnUnreadableList() async throws {
        let receiver = DictationFixtureReceiver()
        let harness = DictationControllerHarness(text: "deploy fase api today")
        defer { harness.controller.cancel() }
        harness.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        harness.defaults.set(true, forKey: DictationEditLearning.defaultsKey)
        harness.defaults.set("not json", forKey: DictationController.replacementsKey)
        var dependencies = dependencies(harness, receiver: receiver)
        dependencies.waitForEditLearning = { _ in }
        dependencies.captureDestination = {
            var destination = CapturedDictationDestination(name: "Receiver", canRetry: true) { receiver.insert($0) }
            destination.lastInsertion = {
                DictationInsertion(
                    text: "deploy fase api today", insertedAt: harness.now, isIntact: { false },
                    edit: { _, _ in nil }, readEditedSpan: { "deploy FastAPI today" })
            }
            return destination
        }
        try await dictate(harness, dependencies)
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.controller.learnableCorrection == nil)
    }

    @Test
    func aListThatBecomesUnreadableAfterTheOfferIsKept() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "ship it on friday")
        defer { first.controller.cancel() }
        try await dictate(first, dependencies(first, receiver: receiver))
        let command = DictationControllerHarness(text: "change friday to monday", controller: first.controller)
        try await dictate(command, dependencies(command, receiver: receiver))
        #expect(first.controller.learnableCorrection != nil)

        command.defaults.set("not json", forKey: DictationController.replacementsKey)
        first.controller.learnCorrection()
        #expect(command.defaults.string(forKey: DictationController.replacementsKey) == "not json")
        #expect(command.defaults.object(forKey: DictationController.vocabularyKey) == nil)
    }

    /// One dictation and the correction after it; `model` is what Polish gets back before its own checks.
    private func correct(
        _ heard: String, _ command: String? = nil, corrections: Bool = true, mode: DictationTextMode = .clean,
        model: String? = nil
    ) async throws -> String {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: heard)
        defer { first.controller.cancel() }
        for text in [heard, command].compactMap(\.self) {
            let harness = text == heard ? first : DictationControllerHarness(text: text, controller: first.controller)
            harness.defaults.set(mode.rawValue, forKey: DictationTextPreferences.modeKey)
            var dependencies = dependencies(harness, receiver: receiver)
            harness.defaults.set(corrections, forKey: DictationCorrections.defaultsKey)
            dependencies.polishDictation = { text, _, _, _, _ in
                await PolishDictation(polisher: FixedPolisher(rewrite: model ?? text))(text)
            }
            try await dictate(harness, dependencies)
        }
        return receiver.text
    }

    private struct FixedPolisher: DictationTextPolishing {
        let rewrite: String

        func polish(_ text: String, recipe: String?, vocabulary: [String]) async throws -> String { rewrite }
    }

    @Test(arguments: [
        ("it costs twenty dollars", "change twenty to thirty", "it costs thirty dollars"),
        ("it costs twenty dollars", "change twenty dollars to thirty dollars", "it costs thirty dollars"),
        ("cuesta veinte dólares", "cambia dólares por euros", "cuesta veinte euros"),
        ("it costs twenty dollars today", "delete twenty dollars", "it costs today"),
        ("twenty people came and it costs twenty dollars", "change twenty to thirty",
         "twenty people came and it costs thirty dollars"),
        ("five apples for twenty-five dollars", "change five to six", "five apples for twenty-six dollars"),
        ("it costs twenty dollars and fifty cents", "change and to or", "it costs twenty dollars or fifty cents"),
        ("we grew", "change grew to grew five percent", "we grew five percent")
    ])
    func withCorrectionsOnAmountsStayInWords(_ heard: String, _ command: String, _ corrected: String) async throws {
        #expect(try await correct(heard) == heard)
        #expect(try await correct(heard, command) == corrected)
    }

    @Test
    func withCorrectionsOnPolishAndLiteralModeAreCorrectedAsInserted() async throws {
        let polished = try await correct(
            "it costs twenty dollars today", "change twenty to thirty", mode: .polish,
            model: "It costs twenty dollars today.")
        #expect(polished == "It costs thirty dollars today.")
        let figures = try await correct(
            "it costs $20 today", "change $20 to $30", mode: .polish, model: "It costs $20 today.")
        #expect(figures == "It costs $30 today.")
        // The rewrite is refused, and Secreteo does not write its amounts to save it.
        let refused = try await correct("it costs $20 today", mode: .polish, model: "It costs twenty dollars today.")
        #expect(refused == "it costs $20 today")
        let literal = try await correct("it costs lunch", "change lunch to twenty dollars", mode: .literal)
        #expect(literal == "it costs twenty dollars")
    }

    @Test
    func withCorrectionsOnLiteralStillLeavesNoTrace() async throws {
        #expect(try await correct("type literal twenty dollars") == "type twenty dollars")
        #expect(try await correct("type literal new line") == "type new line")
    }

    @Test
    func withCorrectionsOffAmountsAreFigures() async throws {
        #expect(try await correct("it costs twenty dollars", corrections: false) == "it costs $20")
        let polished = try await correct(
            "it costs twenty dollars today", corrections: false, mode: .polish, model: "It costs twenty dollars today.")
        #expect(polished == "It costs $20 today.")
    }
}
