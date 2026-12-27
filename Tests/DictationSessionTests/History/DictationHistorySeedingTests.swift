import DictationKit
import DictationStore
import Foundation
import XCTest

@testable import DictationSession

@MainActor
final class DictationHistorySeedingTests: XCTestCase {
    func testSeedDictationHistoryDiffEnablesKeepsOriginalAndSeedsThreeRowsInDescendingOrder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-diff-seed-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent(DictationStore.fileName)
        let suite = ScratchDefaults("DictationHistorySeedingTests")
        addTeardownBlock { suite.remove() }

        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: ["-seed-dictation-history", "-seed-dictation-history-diff"],
            defaults: suite.defaults,
            dictationStoreURL: url)

        await feature.loadDictationHistory()

        XCTAssertTrue(feature.history.policy.isEnabled)
        XCTAssertTrue(feature.history.policy.keepsOriginal)
        XCTAssertEqual(feature.history.records.count, 3)

        let rows = feature.history.records
        XCTAssertGreaterThan(rows[0].createdAt, rows[1].createdAt)
        XCTAssertGreaterThan(rows[1].createdAt, rows[2].createdAt)

        XCTAssertEqual(rows[0].text, "Check the Kubernetes cluster at Cognosos and AntigravityWorkspace?")
        XCTAssertEqual(rows[0].originalText, "um, check the cubernetis cluster at con osos and anti gravity work space")
        XCTAssertEqual(rows[0].mode, .polish)
        XCTAssertEqual(rows[0].applicationName, "Slack")
        XCTAssertEqual(rows[0].delivery, .verified)

        XCTAssertEqual(rows[1].text, "Ship the patch.")
        XCTAssertEqual(rows[1].originalText, "  Ship the patch.  ")
        XCTAssertEqual(rows[1].mode, .clean)
        XCTAssertEqual(rows[1].applicationName, "Notes")
        XCTAssertEqual(rows[1].delivery, .verified)

        XCTAssertEqual(rows[2].text, "Deploy FastAPI today.")
        XCTAssertEqual(rows[2].originalText, "eh deploy fase api today")
        XCTAssertEqual(rows[2].mode, .clean)
        XCTAssertEqual(rows[2].applicationName, "Mail")
        XCTAssertEqual(rows[2].delivery, .notDelivered)
    }
}
