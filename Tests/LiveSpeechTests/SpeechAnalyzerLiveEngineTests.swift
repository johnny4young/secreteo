import Foundation
import SpeechCore
import XCTest

@testable import LiveSpeech

final class SpeechAnalyzerLiveEngineTests: XCTestCase {
    func testReadinessDoesNotTreatAutomaticOrUnsupportedLanguageAsInstalled() {
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: nil, available: true, supported: "en_US", installed: ["en_US"]),
            .languageRequired)
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "auto", available: true, supported: "en_US", installed: ["en_US"]),
            .languageRequired)
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "es", available: false, supported: "es_ES", installed: ["es_ES"]),
            .unavailable)
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "es", available: true, supported: "en_US", installed: ["en_US"]),
            .unsupported("es"))
    }

    func testReadinessPrefersAnAlreadyInstalledEquivalentLanguage() {
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "es", available: true, supported: "es_CL", installed: ["es_ES"]),
            .ready("es_ES"))
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "es", available: true, supported: "es_CL", installed: ["es_CL"]),
            .ready("es_CL"))
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "en", available: true, supported: nil, installed: []),
            .unsupported("en"))
        XCTAssertEqual(
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "en", available: true, supported: "en_US", installed: ["es_ES"]),
            .needsDownload("en_US"))
    }

    func testFinalResultGateRejectsEmptyInvalidAndOverlappingRanges() throws {
        let meetingID = MeetingID()
        func segment(
            _ text: String,
            start: Double,
            end: Double,
            final: Bool = true
        ) -> TranscriptSegment {
            TranscriptSegment(
                meetingID: meetingID,
                channel: .microphone,
                text: text,
                startTime: start,
                endTime: end,
                isFinal: final)
        }
        var gate = SpeechAnalyzerFinalResultGate()
        XCTAssertTrue(try gate.accept(segment("old", start: 0, end: 2, final: false)))
        XCTAssertFalse(try gate.accept(segment("  ", start: 0, end: 20)))
        XCTAssertTrue(try gate.accept(segment("one", start: 0, end: 2)))
        XCTAssertTrue(try gate.accept(segment("dos", start: 2, end: 3)))
        XCTAssertNoThrow(try gate.finish())
        XCTAssertThrowsError(try gate.accept(segment("repeat", start: 2.9, end: 4)))
        XCTAssertThrowsError(try gate.accept(segment("invalid", start: .nan, end: 5)))
        XCTAssertThrowsError(try gate.accept(segment("reverse", start: 6, end: 5)))
    }

    func testUnconfirmedTailFailsClosedAndLateVolatileCannotReviseAConfirmedRange() throws {
        let meetingID = MeetingID()
        func segment(_ text: String, start: Double, end: Double, final: Bool) -> TranscriptSegment {
            TranscriptSegment(meetingID: meetingID, channel: .microphone,
                              text: text, startTime: start, endTime: end, isFinal: final)
        }
        var gate = SpeechAnalyzerFinalResultGate()
        XCTAssertTrue(try gate.accept(segment("Do not send", start: 0, end: 1, final: false)))
        XCTAssertThrowsError(try gate.finish())
        XCTAssertTrue(try gate.accept(segment("Do not send", start: 0, end: 1, final: true)))
        XCTAssertFalse(try gate.accept(segment("Send", start: 0, end: 1, final: false)))
        XCTAssertNoThrow(try gate.finish())
    }

    func testShortFinalCannotConfirmTheRestOfALongerVolatileRange() throws {
        let meetingID = MeetingID()
        var gate = SpeechAnalyzerFinalResultGate()
        XCTAssertTrue(try gate.accept(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "Do not publish the rest",
            startTime: 0, endTime: 2, isFinal: false)))
        XCTAssertTrue(try gate.accept(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "Do not publish",
            startTime: 0, endTime: 1, isFinal: true)))
        XCTAssertThrowsError(try gate.finish())
    }

    func testAdjacentFinalRangesTogetherConfirmOneLongerVolatileRange() throws {
        let meetingID = MeetingID()
        var gate = SpeechAnalyzerFinalResultGate()
        func segment(_ text: String, start: Double, end: Double, final: Bool)
            -> TranscriptSegment {
            TranscriptSegment(meetingID: meetingID, channel: .microphone,
                              text: text, startTime: start, endTime: end, isFinal: final)
        }
        XCTAssertTrue(try gate.accept(segment("one two", start: 0, end: 2, final: false)))
        XCTAssertTrue(try gate.accept(segment("one", start: 0, end: 1, final: true)))
        XCTAssertThrowsError(try gate.finish(), "the second half is not confirmed yet")
        XCTAssertTrue(try gate.accept(segment("two", start: 1, end: 2, final: true)))
        XCTAssertNoThrow(try gate.finish())
    }

    func testTranscriberSelectorUsesDictationTranscriberForVocabularyWithSafeFallback() async {
        let enUS = Locale(identifier: "en_US")
        let esCL = Locale(identifier: "es_CL")
        let esES = Locale(identifier: "es_ES")

        // Empty vocabulary stays on SpeechTranscriber without probing DictationTranscriber.
        let noVocab = await SpeechAnalyzerTranscriberSelector.select(
            locale: enUS,
            vocabulary: [],
            probe: .init(
                supportedDictationLocale: { _ in
                    XCTFail("Empty vocabulary should not probe DictationTranscriber")
                    return enUS
                },
                installedDictationLocales: { [enUS] }))
        XCTAssertEqual(noVocab, .speechTranscriber(enUS))

        // Non-empty vocabulary picks DictationTranscriber when the supported locale is installed.
        let withVocab = await SpeechAnalyzerTranscriberSelector.select(
            locale: enUS,
            vocabulary: ["Parakeet", "Secreteo"],
            probe: .init(
                supportedDictationLocale: { _ in enUS },
                installedDictationLocales: { [enUS] }))
        XCTAssertEqual(withVocab, .dictationTranscriber(enUS))

        // Equivalent installed language variant is accepted without re-downloading.
        let equivalent = await SpeechAnalyzerTranscriberSelector.select(
            locale: esCL,
            vocabulary: ["Cognosos"],
            probe: .init(
                supportedDictationLocale: { _ in esCL },
                installedDictationLocales: { [esES] }))
        XCTAssertEqual(equivalent, .dictationTranscriber(esES))

        // Unsupported locale falls back to SpeechTranscriber without blocking dictation.
        let unsupported = await SpeechAnalyzerTranscriberSelector.select(
            locale: enUS,
            vocabulary: ["Parakeet"],
            probe: .init(
                supportedDictationLocale: { _ in nil },
                installedDictationLocales: { [enUS] }))
        XCTAssertEqual(unsupported, .speechTranscriber(enUS))

        // Supported but uninstalled DictationTranscriber asset falls back to SpeechTranscriber.
        let missingAsset = await SpeechAnalyzerTranscriberSelector.select(
            locale: enUS,
            vocabulary: ["Parakeet"],
            probe: .init(
                supportedDictationLocale: { _ in enUS },
                installedDictationLocales: { [esES] }))
        XCTAssertEqual(missingAsset, .speechTranscriber(enUS))

        // Whitespace-only vocabulary stays on SpeechTranscriber without probing.
        let blankVocab = await SpeechAnalyzerTranscriberSelector.select(
            locale: enUS,
            vocabulary: ["", "   \n "],
            probe: .init(
                supportedDictationLocale: { _ in
                    XCTFail("Blank vocabulary should not probe DictationTranscriber")
                    return enUS
                },
                installedDictationLocales: { [enUS] }))
        XCTAssertEqual(blankVocab, .speechTranscriber(enUS))

        // Canonical BCP-47 comparison prefers exact en-US over lexicographically earlier en_AU.
        let enUSHyphen = Locale(identifier: "en-US")
        let enAU = Locale(identifier: "en_AU")
        let canonicalMatch = await SpeechAnalyzerTranscriberSelector.select(
            locale: enUSHyphen,
            vocabulary: ["Parakeet"],
            probe: .init(
                supportedDictationLocale: { _ in enUSHyphen },
                installedDictationLocales: { [enAU, enUS] }))
        XCTAssertEqual(canonicalMatch, .dictationTranscriber(enUS))

        // Different scripts or Chinese dialects must not cross-match (zh_CN never picks zh_HK or zh_TW).
        let zhCN = Locale(identifier: "zh_CN")
        let zhHK = Locale(identifier: "zh_HK")
        let zhTW = Locale(identifier: "zh_TW")
        let scriptMismatch = await SpeechAnalyzerTranscriberSelector.select(
            locale: zhCN,
            vocabulary: ["Secreteo"],
            probe: .init(
                supportedDictationLocale: { _ in zhCN },
                installedDictationLocales: { [zhHK, zhTW] }))
        XCTAssertEqual(scriptMismatch, .speechTranscriber(zhCN))
    }
}
