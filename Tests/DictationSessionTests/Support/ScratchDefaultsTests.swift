import Foundation
import Testing

struct ScratchDefaultsTests {
    private var realPreferences: [String] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    @Test func aStoredValueLivesInTheScratchDirectoryAndRemovalLeavesNoFile() throws {
        let suite = ScratchDefaults("scratch-defaults-proof")
        defer { suite.remove() }
        let unique = suite.directory.lastPathComponent
        suite.defaults.set("kept", forKey: "stored")
        suite.defaults.synchronize()

        #expect(FileManager.default.fileExists(atPath: suite.plist.path))
        #expect(suite.defaults.persistentDomain(forName: suite.name)?["stored"] as? String == "kept")
        #expect(!realPreferences.contains { $0.contains(unique) })

        suite.remove()
        #expect(!FileManager.default.fileExists(atPath: suite.plist.path))
        #expect(!FileManager.default.fileExists(atPath: suite.directory.path))
        #expect(suite.defaults.object(forKey: "stored") == nil)
        #expect(!realPreferences.contains { $0.contains(unique) })
    }

    @Test func twoSuitesWithOneLabelDoNotShareAStore() {
        let first = ScratchDefaults("scratch-defaults-twin")
        let second = ScratchDefaults("scratch-defaults-twin")
        defer {
            first.remove()
            second.remove()
        }
        first.defaults.set(true, forKey: "stored")
        #expect(first.name != second.name)
        #expect(second.defaults.object(forKey: "stored") == nil)
    }
}
