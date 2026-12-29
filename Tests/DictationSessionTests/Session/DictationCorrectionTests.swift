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
    func spokenCorrectionsMatchCleanFormattedQuantitiesAndCodeMentions() async throws {
        let receiver = DictationFixtureReceiver()
        let first = DictationControllerHarness(text: "costs twenty dollars")
        defer { first.controller.cancel() }
        first.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(first, dependencies(first, receiver: receiver))
        #expect(receiver.text == "costs $20")

        let replace = DictationControllerHarness(
            text: "change twenty dollars to thirty dollars", controller: first.controller)
        replace.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(replace, dependencies(replace, receiver: receiver))
        #expect(receiver.text == "costs $30")

        // Delete against a Clean-formatted @file mention when preservesCodeTokens is enabled.
        let codeReceiver = DictationFixtureReceiver()
        let codeBundle = "com.secreteo.test.code-editor"
        let profile = DictationApplicationTextProfile(
            bundleIdentifier: codeBundle, mode: .clean, preservesCodeTokens: true)
        let profileJSON = try DictationTextPreferences.encodeProfiles([profile])

        func codeDeps(_ harness: DictationControllerHarness) -> DictationSessionDependencies {
            harness.defaults.set(profileJSON, forKey: DictationTextPreferences.profilesKey)
            var deps = dependencies(harness, receiver: codeReceiver)
            deps.captureDestination = {
                var destination = CapturedDictationDestination(
                    name: "Code", bundleIdentifier: codeBundle, canRetry: true
                ) { codeReceiver.insert($0) }
                destination.lastInsertion = { codeReceiver.last }
                return destination
            }
            return deps
        }

        let codeFirst = DictationControllerHarness(text: "check at Package.swift please")
        defer { codeFirst.controller.cancel() }
        try await dictate(codeFirst, codeDeps(codeFirst))
        #expect(codeReceiver.text == "check @Package.swift please")

        let codeDelete = DictationControllerHarness(
            text: "delete at Package.swift", controller: codeFirst.controller)
        try await dictate(codeDelete, codeDeps(codeDelete))
        #expect(codeReceiver.text == "check please")

        // Pure punctuation commands must not match via target normalization ("delete question mark").
        let punctReceiver = DictationFixtureReceiver()
        let punctFirst = DictationControllerHarness(text: "is it ready question mark")
        defer { punctFirst.controller.cancel() }
        punctFirst.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(punctFirst, dependencies(punctFirst, receiver: punctReceiver))
        #expect(punctReceiver.text == "is it ready?")

        let punctDelete = DictationControllerHarness(
            text: "delete question mark", controller: punctFirst.controller)
        punctDelete.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(punctDelete, dependencies(punctDelete, receiver: punctReceiver))
        #expect(punctReceiver.text.hasPrefix("is it ready?"))
    }

    @Test
    func spokenCorrectionFallbackAvoidsSelfCorrectionsPartialTokensAndAllowsLiteralReplacement() async throws {
        // #12a: Self-corrections must NOT run inside correction target normalization.
        let bobReceiver = DictationFixtureReceiver()
        let bobFirst = DictationControllerHarness(text: "hello Bob today")
        defer { bobFirst.controller.cancel() }
        bobFirst.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(bobFirst, dependencies(bobFirst, receiver: bobReceiver))
        #expect(bobReceiver.text == "hello Bob today")

        let bobCmd = DictationControllerHarness(
            text: "delete the draft, scratch that, Bob", controller: bobFirst.controller)
        bobCmd.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(bobCmd, dependencies(bobCmd, receiver: bobReceiver))
        #expect(bobReceiver.text.hasPrefix("hello Bob today"))

        // #12b: Formatted quantity target "$20" must not partially edit "$20.50" or "$20,000".
        let centsReceiver = DictationFixtureReceiver()
        let centsFirst = DictationControllerHarness(text: "costs twenty dollars and fifty cents")
        defer { centsFirst.controller.cancel() }
        centsFirst.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(centsFirst, dependencies(centsFirst, receiver: centsReceiver))
        #expect(centsReceiver.text == "costs $20.50")

        let centsCmd = DictationControllerHarness(
            text: "change twenty dollars to thirty dollars", controller: centsFirst.controller)
        centsCmd.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(centsCmd, dependencies(centsCmd, receiver: centsReceiver))
        #expect(centsReceiver.text.hasPrefix("costs $20.50"))

        let groupedReceiver = DictationFixtureReceiver()
        let groupedFirst = DictationControllerHarness(text: "costs twenty thousand dollars")
        defer { groupedFirst.controller.cancel() }
        groupedFirst.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(groupedFirst, dependencies(groupedFirst, receiver: groupedReceiver))
        #expect(groupedReceiver.text == "costs $20,000")

        let groupedCmd = DictationControllerHarness(
            text: "change twenty dollars to thirty dollars", controller: groupedFirst.controller)
        groupedCmd.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(groupedCmd, dependencies(groupedCmd, receiver: groupedReceiver))
        #expect(groupedReceiver.text.hasPrefix("costs $20,000"))

        // #12b: Formatted "@Sources" must not partially edit "@Sources/ParakeetEngine.swift".
        let codeReceiver = DictationFixtureReceiver()
        let codeBundle = "com.secreteo.test.code-editor"
        let profile = DictationApplicationTextProfile(
            bundleIdentifier: codeBundle, mode: .clean, preservesCodeTokens: true)
        let profileJSON = try DictationTextPreferences.encodeProfiles([profile])

        func codeDeps(_ harness: DictationControllerHarness) -> DictationSessionDependencies {
            harness.defaults.set(profileJSON, forKey: DictationTextPreferences.profilesKey)
            var deps = dependencies(harness, receiver: codeReceiver)
            deps.captureDestination = {
                var destination = CapturedDictationDestination(
                    name: "Code", bundleIdentifier: codeBundle, canRetry: true
                ) { codeReceiver.insert($0) }
                destination.lastInsertion = { codeReceiver.last }
                return destination
            }
            return deps
        }

        let pathFirst = DictationControllerHarness(text: "check at Sources/ParakeetEngine.swift please")
        defer { pathFirst.controller.cancel() }
        try await dictate(pathFirst, codeDeps(pathFirst))
        #expect(codeReceiver.text == "check @Sources/ParakeetEngine.swift please")

        let pathDelete = DictationControllerHarness(
            text: "delete arroba Sources", controller: pathFirst.controller)
        try await dictate(pathDelete, codeDeps(pathDelete))
        #expect(codeReceiver.text.hasPrefix("check @Sources/ParakeetEngine.swift please"))

        // #12c: "change twenty dollars to literal twenty dollars" replaces "$20" with "twenty dollars".
        let litReceiver = DictationFixtureReceiver()
        let litFirst = DictationControllerHarness(text: "costs twenty dollars")
        defer { litFirst.controller.cancel() }
        litFirst.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(litFirst, dependencies(litFirst, receiver: litReceiver))
        #expect(litReceiver.text == "costs $20")

        let litCmd = DictationControllerHarness(
            text: "change twenty dollars to literal twenty dollars", controller: litFirst.controller)
        litCmd.defaults.set(DictationTextMode.clean.rawValue, forKey: DictationTextPreferences.modeKey)
        try await dictate(litCmd, dependencies(litCmd, receiver: litReceiver))
        #expect(litReceiver.text == "costs twenty dollars")
    }
}
