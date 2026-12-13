import Foundation
import XCTest

@testable import LiveSpeech

final class TranscriptionTextFilterTests: XCTestCase {
    func testAPhraseIsFoldedToLowercaseWordsSeparatedByOneSpace() {
        let cases = [
            ("  Héllo,   WORLD!! ", "hello world"),
            ("¿Cómo estás, señor?", "como estas senor"),
            ("state-of-the-art", "state of the art"),
            ("Room 42B", "room 42b"),
            ("line one\nline\ttwo", "line one line two"),
            ("ok 👍 go", "ok go"),
            ("already normal", "already normal"),
            ("", ""),
            (" \n ", ""),
            ("…?!", "")
        ]
        for (text, phrase) in cases {
            XCTAssertEqual(TranscriptionTextFilter.normalizedPhrase(text), phrase, text)
        }
    }

    func testNormalizingAPhraseTwiceChangesNothing() {
        for text in ["  Héllo,   WORLD!! ", "¿Cómo estás, señor?", "state-of-the-art", "DDDDD ....", ""] {
            let once = TranscriptionTextFilter.normalizedPhrase(text)
            XCTAssertEqual(TranscriptionTextFilter.normalizedPhrase(once), once, text)
        }
    }

    func testRepeatedCharacterRunsAndPunctuationAreNoise() {
        for text in ["DDDDD", "kkkkkk", "....", "", "   ", "?!", "aaa bbb", "DDD. ddd!", "ÁÁÁ", "Mmm...", "000"] {
            XCTAssertTrue(TranscriptionTextFilter.isCharacterNoise(text), text)
        }
    }

    func testRealWordsAreNeverNoise() {
        for text in [
            "dado", "hello", "sí", "ok", "aa", "a", "aab", "1000", "no no no", "a a a", "aaa dado",
            "lll is the code name", "Mmm, that works."
        ] {
            XCTAssertFalse(TranscriptionTextFilter.isCharacterNoise(text), text)
        }
    }

    func testALeadingSpeakerLabelOrDialogueDashIsStripped() {
        let cases = [
            ("JOHN MUELLER: hello there", "hello there"),
            ("ANA: hola", "hola"),
            ("ÁNGEL:  hola", "hola"),
            ("JEAN-LUC PICARD: engage", "engage"),
            ("- hello", "hello"),
            ("-- hello", "hello"),
            ("-\thello - world", "hello - world")
        ]
        for (text, stripped) in cases {
            XCTAssertEqual(TranscriptionTextFilter.strippingCaptionMarkers(text), stripped, text)
        }
    }

    func testTextWithoutALeadingMarkerSurvivesUnchanged() {
        for text in [
            "", "hello there", "Hello: world", "John Mueller: hi", "OK: fine", "A: yes", "USA is big",
            "JOHN:", "It was JOHN: yes", "ONE TWO THREE FOUR: go", "-5 degrees", "well-known fact",
            "hello - world", "he said\n- hello"
        ] {
            XCTAssertEqual(TranscriptionTextFilter.strippingCaptionMarkers(text), text, text)
        }
    }
}
