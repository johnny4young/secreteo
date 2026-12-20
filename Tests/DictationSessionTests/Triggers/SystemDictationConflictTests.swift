import Foundation
import Synchronization
import Testing

@testable import DictationSession

/// Disposable features write the process-wide argument domain, so this suite runs serialized under its guard.
@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct SystemDictationConflictTests {
    @Test
    func modifierDoubleTapConflictsTracksPreferencesAndRefreshesOnWindowActivation() throws {
        let suite = ScratchDefaults("system-dictation-conflict")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: DictationController.defaultsKey)
        defaults.set(ModifierKeySetting.rightCommand.rawValue, forKey: ModifierKeySetting.defaultsKey)

        let shortcut = Mutex(SystemDictationShortcut.eitherCommandTwice)
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false, fnKeyIsFree: true)
        environment.systemDictationShortcut = { shortcut.withLock { $0 } }
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: ["-use-temp-store"], defaults: defaults, environment: environment)
        defer { feature.settingsWindowClosed() }

        #expect(!feature.modifierDoubleTapConflicts, "double-tap is off by default")

        feature.preference(ModifierKeySetting.doubleTapDefaultsKey, default: false).wrappedValue = true
        #expect(feature.modifierDoubleTapConflicts)

        feature.preference(ModifierKeySetting.defaultsKey, default: "").wrappedValue =
            ModifierKeySetting.rightOption.rawValue
        #expect(!feature.modifierDoubleTapConflicts)

        feature.preference(ModifierKeySetting.defaultsKey, default: "").wrappedValue =
            ModifierKeySetting.rightCommand.rawValue
        #expect(feature.modifierDoubleTapConflicts)

        shortcut.withLock { $0 = .off }
        feature.settingsWindowChanged(isKey: true)
        #expect(!feature.modifierDoubleTapConflicts, "returning from System Settings refreshes the warning")
    }
}
