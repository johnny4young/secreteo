import Foundation
import XCTest

extension XCTestCase {
    /// Scratch defaults that this test's teardown removes, with whatever a disposable
    /// feature left in the process-wide argument domain, which every suite reads first.
    func scratchSuite(_ label: String) -> ScratchDefaults {
        let suite = ScratchDefaults(label)
        // Safe: an immutable copy that only this test's teardown reads.
        nonisolated(unsafe) let original = UserDefaults.standard
            .volatileDomain(forName: UserDefaults.argumentDomain)
        addTeardownBlock {
            UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
            suite.remove()
        }
        return suite
    }

    func scratchDefaults(_ label: String) -> UserDefaults {
        scratchSuite(label).defaults
    }
}
