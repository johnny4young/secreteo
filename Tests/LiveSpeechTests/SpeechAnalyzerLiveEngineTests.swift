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

    func testAnotherInstalledRegionServesDictationButStillNeedsTheRightOne() {
        func resolve(_ installed: [String], acceptsOtherRegion: Bool) -> SpeechAnalyzerLiveReadiness {
            SpeechAnalyzerLiveReadiness.resolve(
                requested: "en", available: true, supported: "en_GB", installed: installed,
                acceptsOtherRegion: acceptsOtherRegion, current: Locale(identifier: "en_GB"))
        }
        XCTAssertEqual(resolve(["en_AU"], acceptsOtherRegion: false), .needsDownload("en_GB"))
        XCTAssertEqual(resolve(["en_AU"], acceptsOtherRegion: true), .ready("en_AU"))
        XCTAssertEqual(resolve(["en_AU", "en_US"], acceptsOtherRegion: true), .ready("en_US"))
        XCTAssertEqual(resolve(["en_AU", "en_GB", "en_US"], acceptsOtherRegion: true), .ready("en_GB"))
        XCTAssertEqual(resolve(["en-GB"], acceptsOtherRegion: false), .ready("en_GB"))
        XCTAssertEqual(resolve(["es_ES"], acceptsOtherRegion: true), .needsDownload("en_GB"))
    }

    func testReadinessRequiresTheSupportedLanguage() {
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

    func testSilenceAroundAConfirmedPhraseIsNotUnconfirmedText() throws {
        let meetingID = MeetingID()
        func segment(_ text: String, start: Double, end: Double, final: Bool) -> TranscriptSegment {
            TranscriptSegment(meetingID: meetingID, channel: .microphone,
                              text: text, startTime: start, endTime: end, isFinal: final)
        }
        var gate = SpeechAnalyzerFinalResultGate()
        XCTAssertTrue(try gate.accept(segment("Maybe we should.", start: 0, end: 3, final: true)))
        // Ranges Apple Speech reported for a phrase between two pauses.
        XCTAssertTrue(try gate.accept(segment("wait before merging.", start: 3, end: 6.8, final: false)))
        XCTAssertTrue(try gate.accept(segment("Wait before merging", start: 3.48, end: 5.88, final: true)))
        XCTAssertNoThrow(try gate.finish())

        XCTAssertTrue(try gate.accept(segment("do not publish the rest", start: 6, end: 9, final: false)))
        XCTAssertTrue(try gate.accept(segment("Do not publish", start: 6.5, end: 8, final: true)))
        XCTAssertThrowsError(try gate.finish())
    }

    func testWordsNoFinalSaidStayUnconfirmed() throws {
        typealias Piece = (text: String, start: Double, end: Double)
        func confirms(_ volatiles: [Piece], _ finals: [Piece]) throws -> Bool {
            var gate = SpeechAnalyzerFinalResultGate()
            for (pieces, isFinal) in [(volatiles, false), (finals, true)] {
                for piece in pieces {
                    _ = try gate.accept(TranscriptSegment(
                        meetingID: MeetingID(), channel: .microphone, text: piece.text,
                        startTime: piece.start, endTime: piece.end, isFinal: isFinal))
                }
            }
            return (try? gate.finish()) != nil
        }
        // A repeated last word, a neighbour's final, and words lost before or between finals.
        XCTAssertFalse(try confirms(
            [("Send it to Ana but do not publish it", 0, 6)], [("Send it", 0, 1.5)]))
        XCTAssertFalse(try confirms([("no no no", 0, 3)], [("no", 0, 2)]))
        XCTAssertFalse(try confirms(
            [("Please review the document", 0, 4), ("do not send", 4, 7)], [("Please review the document", 0, 4.2)]))
        XCTAssertFalse(try confirms([("send it", 0, 4), ("send it", 4, 7)], [("Send it", 0, 4.2)]))
        XCTAssertFalse(try confirms([("23 no", 0, 3)], [("twenty three", 0, 1)]))
        XCTAssertFalse(try confirms([("Do not publish the rest", 0, 4)], [("publish the rest", 1, 4)]))
        XCTAssertFalse(try confirms([("Do not send", 0, 2)], [("the invoice", 3, 4)]))
        XCTAssertFalse(try confirms([("Do not send", 0, 2)], [("the invoice", 1.9, 4)]))
        // The vocabulary model stretches a last word into the silence after it.
        XCTAssertTrue(try confirms([("thanks", 4.32, 6.24)], [("thanks", 5.52, 7.92)]))
        // Once its own final confirmed a phrase, the next one's final cannot reopen it.
        XCTAssertTrue(try confirms(
            [("Actually, no.", 5.88, 9.7)], [("Actually, no.", 7.92, 8.94), ("merge it now.", 8.94, 10.02)]))
        // Silence around a phrase, also split over two finals or reworded.
        XCTAssertTrue(try confirms([("wait", 0, 6)], [("Wait.", 2, 2.5)]))
        XCTAssertTrue(try confirms([("wait before merging", 0, 4)], [("Wait", 0.2, 1), ("before merging.", 1.5, 3.5)]))
        XCTAssertTrue(try confirms([("wait before merging", 3, 6.8)], [("Wait before merge", 3.48, 5.88)]))
        XCTAssertTrue(try confirms([("check the superupase law", 5, 8.2)], [("Check the superbase law.", 6.7, 8.1)]))
        XCTAssertTrue(try confirms([("the cuban needs cluster", 0, 4)], [("The Kubernetes cluster", 0.2, 3.5)]))
    }

    func testLatePunctuationWithoutAFinalIsNotLostText() throws {
        var gate = SpeechAnalyzerFinalResultGate()
        for (text, start, end, isFinal) in [("Listo", 3.0, 4.0, true), (".", 4.0, 6.0, false)] {
            _ = try gate.accept(TranscriptSegment(
                meetingID: MeetingID(), channel: .microphone, text: text,
                startTime: start, endTime: end, isFinal: isFinal))
        }
        XCTAssertNoThrow(try gate.finish())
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

    func testVocabularyModelAcceptsOnlyTheSameRegion() {
        let enUS = Locale(identifier: "en_US")
        let enAU = Locale(identifier: "en_AU")
        typealias Model = SpeechAnalyzerVocabularyModel

        XCTAssertEqual(Model.resolve(supported: nil, installed: [enUS]), .unsupported)
        XCTAssertEqual(Model.resolve(supported: enUS, installed: []), .needsDownload(enUS))
        XCTAssertEqual(Model.resolve(supported: enUS, installed: [enAU]), .needsDownload(enUS))
        XCTAssertEqual(
            Model.resolve(supported: enUS, installed: [enAU, Locale(identifier: "en-US")]), .installed(enUS))
    }

    func testRequestedLocaleNeverLandsOnAnUnrelatedRegion() {
        let supported = ["en_AU", "en_GB", "en_NZ", "en_US", "es_ES", "es_MX"].map { Locale(identifier: $0) }
        func requested(_ language: String, on current: String, from locales: [Locale]) -> String {
            SpeechAnalyzerLiveReadiness.requestedLocale(
                language: language, supported: locales, current: Locale(identifier: current)).identifier
        }
        XCTAssertEqual(requested("en", on: "en_GB", from: supported), "en_GB")
        XCTAssertEqual(requested("en", on: "en_CO", from: supported), "en_US")
        XCTAssertEqual(requested("es", on: "en_CO", from: supported), "es_MX")
        XCTAssertEqual(requested("es", on: "es_ES", from: supported), "es_ES")
        XCTAssertEqual(requested("en", on: "en_CO", from: []), "en")
    }

    func testFinalResultGateAcceptsStretchedVocabularyRewriteAndNumericNormalization() throws {
        var gate = SpeechAnalyzerFinalResultGate()
        let meetingID = MeetingID()

        XCTAssertTrue(try gate.accept(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "cuban needs", startTime: 4.32, endTime: 6.24, isFinal: false)))
        XCTAssertTrue(try gate.accept(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "Kubernetes", startTime: 5.0, endTime: 7.92, isFinal: true)))
        XCTAssertTrue(try gate.accept(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "twenty five dollars", startTime: 8.0, endTime: 10.0, isFinal: false)))
        XCTAssertTrue(try gate.accept(TranscriptSegment(
            meetingID: meetingID, channel: .microphone, text: "$25", startTime: 8.0, endTime: 9.6, isFinal: true)))

        try gate.finish()
    }

    func testANumberInAFinalExcusesOnlyTheWordsOfThatNumber() throws {
        func confirms(_ heard: String, with final: String) throws -> Bool {
            var gate = SpeechAnalyzerFinalResultGate()
            // A final over the whole range needs no word check, so this one stops short.
            for (text, end, isFinal) in [(heard, 4.0, false), (final, 2.4, true)] {
                _ = try gate.accept(TranscriptSegment(
                    meetingID: MeetingID(), channel: .microphone, text: text,
                    startTime: 0, endTime: end, isFinal: isFinal))
            }
            return (try? gate.finish()) != nil
        }
        XCTAssertFalse(try confirms("send twenty five dollars to maria tomorrow morning", with: "Send $25"))
        XCTAssertFalse(try confirms("send twenty five dollars to maria", with: "Send $25"))
        XCTAssertFalse(try confirms("call me at five and bring the signed report", with: "Call me at 5"))
        XCTAssertFalse(try confirms("manda treinta y uno a maría mañana", with: "Manda 31"))
        XCTAssertTrue(try confirms("send twenty five dollars to maria", with: "Send $25 to Maria."))
        XCTAssertTrue(try confirms("sube noventa y nueve por ciento", with: "Sube 99%"))
        XCTAssertTrue(try confirms("en mil novecientos noventa y nueve", with: "En 1999"))
    }

    func testANeighbourFinalDoesNotConfirmAnUncoveredPhrase() throws {
        typealias Piece = (text: String, start: Double, end: Double)
        func confirms(_ volatiles: [Piece], with final: Piece) throws -> Bool {
            var gate = SpeechAnalyzerFinalResultGate()
            for (piece, isFinal) in volatiles.map({ ($0, false) }) + [(final, true)] {
                _ = try gate.accept(TranscriptSegment(
                    meetingID: MeetingID(), channel: .microphone, text: piece.text,
                    startTime: piece.start, endTime: piece.end, isFinal: isFinal))
            }
            return (try? gate.finish()) != nil
        }
        XCTAssertFalse(try confirms(
            [("please delete nothing", 0, 4)], with: ("see you at the office tomorrow", 2, 7)))
        XCTAssertFalse(try confirms(
            [("please delete nothing", 0, 4), ("see you tomorrow", 4, 7)], with: ("see you tomorrow", 2, 7)))
        XCTAssertFalse(try confirms([("hello", 1, 2), ("big world", 2, 4)], with: ("big world", 1.5, 4)))
    }
}
