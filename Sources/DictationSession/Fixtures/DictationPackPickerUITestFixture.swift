import Foundation

/// Replaces only the disposable app's initial chooser directory, never panel presentation or file I/O.
enum DictationPackPickerUITestFixture {
    static func directory(
        arguments: [String], environment: [String: String], usesTemporaryStore: Bool
    ) -> URL? {
        guard usesTemporaryStore, arguments.contains("-use-temp-store"),
              arguments.contains("-seed-dictation-pack-picker"),
              let root = environment["TMPDIR"], root.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent("dictation-pack-fixtures", isDirectory: true)
    }
}
