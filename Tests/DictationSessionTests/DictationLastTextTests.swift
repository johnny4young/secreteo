import XCTest
@testable import DictationSession

@MainActor
final class DictationLastTextTests: XCTestCase {
    func testExpiredTextIsDroppedFromMemoryWithNobodyAsking() async {
        var finishWait: CheckedContinuation<Void, Never>?
        var waited: Duration?
        let lastText = DictationLastText(observesSystem: false, waitForExpiry: { delay in
            waited = delay
            await withCheckedContinuation { finishWait = $0 }
        })

        lastText.remember("Synthetic words", alternate: "Other words")
        _ = await TestPolling.until { finishWait != nil }
        finishWait?.resume()

        let dropped = await TestPolling.until { lastText.hasStoredText == false }
        XCTAssertTrue(dropped)
        XCTAssertEqual(waited, .seconds(DictationLastText.lifetime))
    }

    func testANewerTextOutlivesTheEarlierExpiry() async {
        var finishWaits: [CheckedContinuation<Void, Never>] = []
        let lastText = DictationLastText(observesSystem: false, waitForExpiry: { _ in
            await withCheckedContinuation { finishWaits.append($0) }
        })

        lastText.remember("First")
        _ = await TestPolling.until { finishWaits.count == 1 }
        lastText.remember("Second")
        _ = await TestPolling.until { finishWaits.count == 2 }
        finishWaits[0].resume()
        await Task.yield()

        XCTAssertEqual(lastText.current, "Second")
        finishWaits[1].resume()
        let dropped = await TestPolling.until { lastText.hasStoredText == false }
        XCTAssertTrue(dropped)
    }

    func testSendingTheSameWordsAgainKeepsTheirAlternate() {
        let lastText = DictationLastText(observesSystem: false, waitForExpiry: { _ in })

        lastText.remember("Polished words.", app: "Notes", alternate: "polished words", isOriginal: true)
        lastText.renew("Polished words.", app: "Mail")

        XCTAssertEqual(lastText.currentAlternate, "polished words")
        XCTAssertTrue(lastText.alternateIsOriginal)
        XCTAssertEqual(lastText.currentEntry?.app, "Mail", "the entry names where the words went last")
    }

    func testSendingOtherWordsDropsTheAlternate() {
        let lastText = DictationLastText(observesSystem: false, waitForExpiry: { _ in })

        lastText.remember("Polished words.", alternate: "polished words", isOriginal: true)
        lastText.renew("polished words")

        XCTAssertEqual(lastText.current, "polished words")
        XCTAssertNil(lastText.currentAlternate, "the alternate belonged to the words it replaced")
        XCTAssertFalse(lastText.alternateIsOriginal)
    }

    func testTakingTheTextWithinItsLifetimeLeavesItStored() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var clears = 0
        let lastText = DictationLastText(now: { clock }, observesSystem: false, waitForExpiry: { _ in })
        lastText.onClear = { clears += 1 }

        lastText.remember("Synthetic words", alternate: "synthetic words")
        clock += DictationLastText.lifetime - 1

        XCTAssertEqual(lastText.takeCurrent(), "Synthetic words")
        XCTAssertEqual(lastText.takeCurrent(), "Synthetic words", "taking it does not consume it")
        XCTAssertEqual(lastText.takeCurrentAlternate(), "synthetic words")
        XCTAssertTrue(lastText.hasStoredText)
        XCTAssertEqual(clears, 0)
    }

    func testTakingAnExpiredTextDropsItOnce() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var clears = 0
        let lastText = DictationLastText(now: { clock }, observesSystem: false, waitForExpiry: { _ in })
        lastText.onClear = { clears += 1 }

        lastText.remember("Synthetic words", app: "Notes", alternate: "synthetic words")
        clock += DictationLastText.lifetime
        XCTAssertTrue(lastText.hasStoredText, "expired words stay until something asks or the expiry fires")

        XCTAssertNil(lastText.takeCurrent())
        XCTAssertFalse(lastText.hasStoredText)
        XCTAssertEqual(clears, 1)
        XCTAssertNil(lastText.takeCurrent())
        XCTAssertNil(lastText.takeCurrentAlternate())
        XCTAssertNil(lastText.currentEntry)
        XCTAssertEqual(clears, 1, "nothing is left to clear a second time")
    }

    func testTakingWithNothingStoredClearsNothing() {
        var clears = 0
        let lastText = DictationLastText(observesSystem: false, waitForExpiry: { _ in })
        lastText.onClear = { clears += 1 }

        XCTAssertNil(lastText.takeCurrent())
        XCTAssertEqual(clears, 0)
    }

    func testWordsRememberedAfterAnExpiryStartAFreshLifetime() {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let lastText = DictationLastText(now: { clock }, observesSystem: false, waitForExpiry: { _ in })

        lastText.remember("First")
        clock += DictationLastText.lifetime
        XCTAssertNil(lastText.takeCurrent())
        lastText.remember("Second")
        clock += DictationLastText.lifetime - 1

        XCTAssertEqual(lastText.takeCurrent(), "Second")
    }

    func testRenewingWithNothingStoredOnlyRemembers() {
        let lastText = DictationLastText(observesSystem: false, waitForExpiry: { _ in })

        lastText.renew("Recovered words")

        XCTAssertEqual(lastText.current, "Recovered words")
        XCTAssertNil(lastText.currentAlternate)
    }
}
