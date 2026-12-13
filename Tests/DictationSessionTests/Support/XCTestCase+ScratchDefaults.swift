import Foundation
import XCTest

extension XCTestCase {
    /// Scratch defaults that this test's teardown removes.
    func scratchSuite(_ label: String) -> ScratchDefaults {
        let suite = ScratchDefaults(label)
        addTeardownBlock { suite.remove() }
        return suite
    }

    func scratchDefaults(_ label: String) -> UserDefaults {
        scratchSuite(label).defaults
    }
}
