import DictationKit
import Foundation
import LocalModelStore
import SpeechCore
import XCTest

@testable import LiveSpeech

/// Opt-in Release lane that observes paired vocabulary term recall (`withoutVocabulary` vs.
/// `withVocabulary`) across installed local engines (Parakeet v3, Parakeet Ultra, and Apple Speech
/// when its locale asset is already installed). Never downloads models and never writes inside the repo.
final class DictationVocabularyRecallTests: XCTestCase {
    private struct HypothesisPair: Encodable {
        let raw: String
        let postRule: String
    }

    private struct ConditionRecord: Encodable {
        let caseID: String
        let familyID: String
        let cohort: String
        let split: String
        let language: String
        let reference: String
        let vocabulary: [String]
        let falseInsertionPool: [String]
        let hypotheses: HypothesisPair
    }

    private struct EngineObservation: Encodable {
        let engine: String
        let revision: String
        let skippedReason: String?
        let withoutVocabulary: [ConditionRecord]
        let withVocabulary: [ConditionRecord]
    }

    private struct Receipt: Encodable {
        let kind = "dictation-vocabulary-recall-observation"
        let schemaVersion = 1
        let corpusSHA256 = DictationModelFixture.sourceDigest
        let manifestSHA256: String
        let engines: [EngineObservation]
    }

    func testPairedVocabularyRecallOnPublicCells() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let audio = env["SECRETEO_VOCAB_RECALL_AUDIO"] else {
            throw XCTSkip("explicit local vocabulary recall observation not requested")
        }
        #if DEBUG
        XCTFail("Real vocabulary observations require Release: vendor DEBUG diagnostics can leak text")
        #else
        guard let models = env["SECRETEO_VOCAB_RECALL_MODELS"], models.hasPrefix("/"),
              let output = env["SECRETEO_VOCAB_RECALL_OUTPUT"], output.hasPrefix("/"),
              !FileManager.default.fileExists(atPath: output),
              !DictationModelFixture.isInsideRepository(output) else {
            XCTFail("vocabulary recall requires an absolute scratch model root and a new absolute output outside repo")
            return
        }

        let audioRoot = URL(fileURLWithPath: audio)
        let profile = env["SECRETEO_VOCAB_RECALL_PROFILE"] ?? "clean"
        let allIDs = try DictationModelFixture.caseIDs(audioRoot: audioRoot)
        let selectedIDs: [String]
        if let explicit = env["SECRETEO_VOCAB_RECALL_CASES"], !explicit.isEmpty {
            selectedIDs = explicit.components(separatedBy: ",")
        } else {
            let vocabIDs = allIDs.filter { $0.hasPrefix("vocab-") && $0.hasSuffix("." + profile) }
            let controlIDs = [
                "en-payment-negation.\(profile)",
                "en-date-correction.\(profile)",
                "es-payment-negation.\(profile)",
                "es-date-correction.\(profile)"
            ].filter { allIDs.contains($0) }
            selectedIDs = vocabIDs + controlIDs
        }

        let fixture = try DictationModelFixture(audioRoot: audioRoot, selectedIDs: selectedIDs)
        let falseInsertionPool = Array(
            Set(fixture.source.families.compactMap(\.vocabulary).flatMap { $0 })
        ).sorted()

        let store = try LocalModelStore(
            location: .directory(URL(fileURLWithPath: models, isDirectory: true)),
            consumer: StoreConsumer(bundleID: "com.example.secreteo-tests", displayName: "Secreteo tests"))

        var observations: [EngineObservation] = []
        let requestedEngines = Set(
            (env["SECRETEO_VOCAB_RECALL_ENGINES"] ?? "parakeet-v3,parakeet-ultra,apple-speech,apple-speech-dictation")
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )

        for (engineID, manifest, checkpoint) in [
            ("parakeet-v3", ModelCatalog.parakeetTdtV3, ParakeetCheckpoint.v3),
            ("parakeet-ultra", ModelCatalog.parakeetUltra, ParakeetCheckpoint.ultra)
        ] where requestedEngines.contains(engineID) {
            if let installation = await store.verifiedInstallation(manifest) {
                let engine = try await ParakeetEngine.load(
                    fromVerifiedDirectory: installation.directory, checkpoint: checkpoint)
                let obs = try await observeParakeet(
                    engineID: engineID, revision: installation.manifestRevision,
                    engine: engine, fixture: fixture, ids: selectedIDs,
                    falseInsertionPool: falseInsertionPool)
                observations.append(obs)
            } else {
                observations.append(EngineObservation(
                    engine: engineID, revision: manifest.revision,
                    skippedReason: "model-not-installed-in-scratch-store",
                    withoutVocabulary: [], withVocabulary: []))
            }
        }

        if requestedEngines.contains("apple-speech") {
            observations.append(try await observeAppleSpeech(
                engineID: "apple-speech", prioritizeVocabulary: false,
                fixture: fixture, ids: selectedIDs, falseInsertionPool: falseInsertionPool))
        }
        if requestedEngines.contains("apple-speech-dictation") {
            observations.append(try await observeAppleSpeech(
                engineID: "apple-speech-dictation", prioritizeVocabulary: true,
                fixture: fixture, ids: selectedIDs, falseInsertionPool: falseInsertionPool))
        }

        try PrivateJSONWriter.write(
            Receipt(manifestSHA256: fixture.manifestDigest, engines: observations),
            to: URL(fileURLWithPath: output))
        #endif
    }

    private func observeParakeet(
        engineID: String,
        revision: String,
        engine: ParakeetEngine,
        fixture: DictationModelFixture,
        ids: [String],
        falseInsertionPool: [String]
    ) async throws -> EngineObservation {
        var withoutRecords: [ConditionRecord] = []
        var withRecords: [ConditionRecord] = []
        for id in ids {
            let (family, _, samples) = try fixture.cell(id)
            let lang = Self.languageBucket(for: family)
            let vocab = family.vocabulary ?? []
            let activeVocab = vocab.isEmpty ? falseInsertionPool : vocab
            let hintsBase = TranscriptionHints(
                language: lang == "mixed" ? nil : lang,
                vocabulary: [],
                allowedLanguages: ["en", "es"]
            )
            let hintsVocab = TranscriptionHints(
                language: lang == "mixed" ? nil : lang,
                vocabulary: activeVocab,
                allowedLanguages: ["en", "es"]
            )
            let rawWithout = try await engine.transcribeFinalSamples(samples, hints: hintsBase) ?? ""
            let rawWith = try await engine.transcribeFinalSamples(samples, hints: hintsVocab) ?? ""
            let postWithout = DictationTextRules.apply(
                rawWithout, replacements: [], removeFillers: true, spokenCommands: false, vocabulary: [])
            let postWith = DictationTextRules.apply(
                rawWith, replacements: [], removeFillers: true, spokenCommands: false, vocabulary: activeVocab)
            let reference = family.acceptedTexts[0]
            withoutRecords.append(ConditionRecord(
                caseID: id, familyID: family.id, cohort: family.cohort, split: family.split,
                language: lang, reference: reference, vocabulary: vocab,
                falseInsertionPool: falseInsertionPool,
                hypotheses: HypothesisPair(raw: rawWithout, postRule: postWithout)))
            withRecords.append(ConditionRecord(
                caseID: id, familyID: family.id, cohort: family.cohort, split: family.split,
                language: lang, reference: reference, vocabulary: vocab,
                falseInsertionPool: falseInsertionPool,
                hypotheses: HypothesisPair(raw: rawWith, postRule: postWith)))
        }
        return EngineObservation(
            engine: engineID, revision: revision, skippedReason: nil,
            withoutVocabulary: withoutRecords, withVocabulary: withRecords)
    }

    private func observeAppleSpeech(
        engineID: String,
        prioritizeVocabulary: Bool,
        fixture: DictationModelFixture,
        ids: [String],
        falseInsertionPool: [String]
    ) async throws -> EngineObservation {
        guard #available(macOS 26, *) else {
            return EngineObservation(
                engine: engineID, revision: "macos-below-26",
                skippedReason: "requires-macos-26",
                withoutVocabulary: [], withVocabulary: [])
        }
        let enState = try await SpeechAnalyzerLiveEngine.readiness(language: "en")
        let esState = try await SpeechAnalyzerLiveEngine.readiness(language: "es")
        guard case .ready(let enID) = enState, case .ready(let esID) = esState else {
            return EngineObservation(
                engine: engineID, revision: "apple-speech-assets-missing",
                skippedReason: "locale-assets-not-installed",
                withoutVocabulary: [], withVocabulary: [])
        }
        let enLocale = Locale(identifier: enID)
        let esLocale = Locale(identifier: esID)
        let enVocabLocale: Locale?
        let esVocabLocale: Locale?
        if prioritizeVocabulary {
            let enV = await SpeechAnalyzerVocabularyModel.current(for: enLocale)
            let esV = await SpeechAnalyzerVocabularyModel.current(for: esLocale)
            guard case .installed(let enVL) = enV, case .installed(let esVL) = esV else {
                return EngineObservation(
                    engine: engineID, revision: "\(enID)+\(esID)",
                    skippedReason: "dictation-transcriber-assets-not-installed",
                    withoutVocabulary: [], withVocabulary: [])
            }
            enVocabLocale = enVL
            esVocabLocale = esVL
        } else {
            enVocabLocale = nil
            esVocabLocale = nil
        }

        let engine = SpeechAnalyzerEngine()
        var withoutRecords: [ConditionRecord] = []
        var withRecords: [ConditionRecord] = []
        for id in ids {
            let (family, _, samples) = try fixture.cell(id)
            let lang = Self.languageBucket(for: family)
            let locale = (lang == "en") ? enLocale : esLocale
            let vocabLocale = (lang == "en") ? enVocabLocale : esVocabLocale
            let vocab = family.vocabulary ?? []
            let activeVocab = vocab.isEmpty ? falseInsertionPool : vocab
            let rawWithout = try await Self.runAppleStream(
                engine: engine, samples: samples, locale: locale, vocabularyLocale: nil,
                hints: TranscriptionHints(
                    language: lang == "en" ? "en" : "es", vocabulary: [], allowedLanguages: ["en", "es"]))
            let rawWith = try await Self.runAppleStream(
                engine: engine, samples: samples, locale: locale, vocabularyLocale: vocabLocale,
                hints: TranscriptionHints(
                    language: lang == "en" ? "en" : "es", vocabulary: activeVocab, allowedLanguages: ["en", "es"]))
            let postWithout = DictationTextRules.apply(
                rawWithout, replacements: [], removeFillers: true, spokenCommands: false, vocabulary: [])
            let postWith = DictationTextRules.apply(
                rawWith, replacements: [], removeFillers: true, spokenCommands: false, vocabulary: activeVocab)
            let reference = family.acceptedTexts[0]
            withoutRecords.append(ConditionRecord(
                caseID: id, familyID: family.id, cohort: family.cohort, split: family.split,
                language: lang, reference: reference, vocabulary: vocab,
                falseInsertionPool: falseInsertionPool,
                hypotheses: HypothesisPair(raw: rawWithout, postRule: postWithout)))
            withRecords.append(ConditionRecord(
                caseID: id, familyID: family.id, cohort: family.cohort, split: family.split,
                language: lang, reference: reference, vocabulary: vocab,
                falseInsertionPool: falseInsertionPool,
                hypotheses: HypothesisPair(raw: rawWith, postRule: postWith)))
        }
        return EngineObservation(
            engine: engineID, revision: "\(enID)+\(esID)", skippedReason: nil,
            withoutVocabulary: withoutRecords, withVocabulary: withRecords)
    }

    private static func runAppleStream(
        engine: SpeechAnalyzerEngine,
        samples: [Float],
        locale: Locale,
        vocabularyLocale: Locale?,
        hints: TranscriptionHints
    ) async throws -> String {
        let stream = AsyncStream<AudioChunk> { continuation in
            let chunkSize = 1_600
            var offset = 0
            while offset < samples.count {
                let end = min(offset + chunkSize, samples.count)
                let slice = Array(samples[offset..<end])
                continuation.yield(AudioChunk(
                    channel: .microphone, samples: slice, sampleRate: 16_000,
                    timestamp: Double(offset) / 16_000.0))
                offset = end
            }
            continuation.finish()
        }
        var finals: [String] = []
        var latest = ""
        for try await segment in engine.transcribe(
            stream, hints: hints, locale: locale, vocabularyLocale: vocabularyLocale
        ) {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if segment.isFinal {
                finals.append(text)
            } else {
                latest = text
            }
        }
        let joined = finals.isEmpty ? latest : finals.joined(separator: " ")
        return TranscriptionTextFilter.strippingCaptionMarkers(joined)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func languageBucket(for family: DictationModelFixture.Source.Family) -> String {
        if family.id.hasPrefix("vocab-en-") || family.id.hasPrefix("en-") { return "en" }
        if family.id.hasPrefix("vocab-es-") || family.id.hasPrefix("es-") { return "es" }
        return "mixed"
    }
}
