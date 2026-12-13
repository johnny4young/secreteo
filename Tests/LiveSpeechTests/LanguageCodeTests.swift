import Foundation
import SpeechCore
import XCTest

final class LanguageCodeTests: XCTestCase {
    func testMissingBlankOrUndeterminedInputIsNoLanguage() {
        let inputs: [String?] = [nil, "", " ", "\n\t", "-", "_", "und", "UND", "und-Latn", " Und_ES "]
        for raw in inputs {
            XCTAssertNil(LanguageCode(raw), raw ?? "nil")
        }
    }

    func testRegionScriptCaseAndSeparatorReduceToThePrimaryCode() {
        let cases = [
            ("es", "es"), ("ES", "es"), ("es-CO", "es"), ("es_MX", "es"), ("EN_us", "en"), (" en-GB\n", "en"),
            ("pt_BR", "pt"), ("zh-Hant-TW", "zh"), ("ZH_hans_cn", "zh"), ("fil", "fil"), ("sr-Latn_RS", "sr")
        ]
        for (raw, identifier) in cases {
            XCTAssertEqual(LanguageCode(raw)?.identifier, identifier, raw)
        }
    }

    func testEverySpellingOfALanguageIsTheSameValue() throws {
        XCTAssertEqual(LanguageCode("EN_us"), .english)
        XCTAssertEqual(LanguageCode(" es-419 "), .spanish)
        XCTAssertNotEqual(LanguageCode("es"), .english)

        let spellings = ["es", "ES", "es-CO", "es_MX"].compactMap { LanguageCode($0) }
        XCTAssertEqual(Set(spellings), [.spanish])

        let portuguese = try XCTUnwrap(LanguageCode("pt_BR"))
        let decoded = try JSONDecoder().decode(LanguageCode.self, from: try JSONEncoder().encode(portuguese))
        XCTAssertEqual(decoded, portuguese)
    }

    func testAPersistedPolicyIsFixedOnlyForARealLanguage() {
        let automatic = TranscriptLanguagePolicy.automatic
        let inputs: [String?] = [nil, "", " ", "und", automatic.persistedValue, "AUTO", " auto "]
        for raw in inputs {
            XCTAssertEqual(TranscriptLanguagePolicy(persistedValue: raw), automatic, raw ?? "nil")
        }
        XCTAssertNil(automatic.languageHint)

        let fixed = TranscriptLanguagePolicy(persistedValue: "ES_co")
        XCTAssertEqual(fixed, .fixed(.spanish))
        XCTAssertEqual(fixed.languageHint, LanguageCode.spanish.identifier)
        for policy in [automatic, fixed, .fixed(.english)] {
            XCTAssertEqual(TranscriptLanguagePolicy(persistedValue: policy.persistedValue), policy)
        }
    }
}
