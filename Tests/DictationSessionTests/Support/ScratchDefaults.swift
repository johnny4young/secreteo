import Foundation

/// A `UserDefaults` suite kept in a scratch directory. A suite named by an absolute path stores
/// its plist at that path, so nothing reaches `~/Library/Preferences`, where removing a domain
/// leaves an empty plist behind and unlinking it loses to a later rewrite.
final class ScratchDefaults: Sendable {
    /// The suite's domain, for `persistentDomain(forName:)`.
    let name: String
    // `UserDefaults` is thread-safe; Foundation does not mark it `Sendable`.
    nonisolated(unsafe) let defaults: UserDefaults
    let directory: URL

    init(_ label: String) {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            preconditionFailure("No scratch directory for test defaults: \(error)")
        }
        name = directory.appendingPathComponent(label).path
        defaults = UserDefaults(suiteName: name)!
    }

    /// The same store through a new `UserDefaults`, as the next launch opens it.
    func reopened() -> UserDefaults { UserDefaults(suiteName: name)! }

    var plist: URL { URL(fileURLWithPath: name + ".plist") }

    /// Call it when the test ends; the store does not remove itself, because a box released
    /// early would delete the directory under defaults still in use.
    func remove() {
        defaults.removePersistentDomain(forName: name)
        defaults.synchronize()
        try? FileManager.default.removeItem(at: directory)
    }
}
