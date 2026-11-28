import XCTest

@testable import DictationSession

final class DictationHistoryQuickPickTests: XCTestCase {
    func testChipsSkipBareDashesAndKeepInnerSymbols() {
        XCTAssertEqual(
            DictationHistoryQuickPick.words(in: "lista - uno — dos – C++ «tres», Uno * node-js"),
            ["lista", "uno", "dos", "C++", "tres", "node-js"])
    }

    func testChipsStopAtTheLimit() {
        let text = (1...30).map { "w\($0)" }.joined(separator: " ")
        XCTAssertEqual(DictationHistoryQuickPick.words(in: text).count, 24)
    }
}
