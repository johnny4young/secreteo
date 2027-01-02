import AppKit
import Polish
import SwiftUI
import Synchronization
import Testing

@testable import DictationSession

@MainActor
struct LocalServerModelLibraryTests {
    @Test
    func switchingEndpointCancelsStaleProbeAndClearsModels() async throws {
        let firstEndpoint = try #require(LocalOpenAIServerPreset.lmStudio.defaultEndpoint)
        let secondEndpoint = try #require(LocalOpenAIServerPreset.llamaOrMLX.defaultEndpoint)
        let firstStarted = Mutex(false)
        let (releaseFirst, finishFirst) = AsyncStream.makeStream(of: Void.self)
        let access = LocalServerModelsAccess(models: { _, endpoint in
            if endpoint == firstEndpoint {
                firstStarted.withLock { $0 = true }
                for await _ in releaseFirst {}
                return [.init(name: "stale-model", parameterSize: "", bytes: 0)]
            }
            return [.init(name: "fresh-model", parameterSize: "", bytes: 0)]
        })
        let library = LocalServerModelLibrary()

        library.refresh(preset: .lmStudio, endpoint: firstEndpoint, using: access)
        for _ in 0..<100 where !firstStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(library.isChecking)

        library.refresh(preset: .llamaOrMLX, endpoint: secondEndpoint, using: access)
        for _ in 0..<100 where !library.hasChecked {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(library.models?.map(\.name) == ["fresh-model"])
        #expect(!library.isChecking)

        finishFirst.finish()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(library.models?.map(\.name) == ["fresh-model"])
    }

    @Test
    func nilEndpointClearsStateWithoutProbing() async throws {
        let called = Mutex(false)
        let access = LocalServerModelsAccess(models: { _, _ in
            called.withLock { $0 = true }
            return [.init(name: "should-not-load", parameterSize: "", bytes: 0)]
        })
        let library = LocalServerModelLibrary()
        let endpoint = try #require(LocalOpenAIServerPreset.lmStudio.defaultEndpoint)

        library.refresh(preset: .lmStudio, endpoint: endpoint, using: LocalServerModelsAccess(models: { _, _ in
            [.init(name: "initial", parameterSize: "", bytes: 0)]
        }))
        for _ in 0..<100 where !library.hasChecked {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(library.models?.map(\.name) == ["initial"])

        library.refresh(preset: .custom, endpoint: nil, using: access)
        #expect(library.models == nil)
        #expect(!library.hasChecked)
        #expect(!library.isChecking)
        #expect(!called.withLock { $0 })
    }

    @Test
    func switchingPresetOnSameEndpointResetsCachedModelsAndCancelsStaleProbe() async throws {
        let sharedEndpoint = try #require(LocalOpenAIServerPreset.llamaOrMLX.defaultEndpoint)
        let firstStarted = Mutex(false)
        let (releaseFirst, finishFirst) = AsyncStream.makeStream(of: Void.self)
        let access = LocalServerModelsAccess(models: { preset, _ in
            if preset == .llamaOrMLX {
                firstStarted.withLock { $0 = true }
                for await _ in releaseFirst {}
                return [.init(name: "stale-llama", parameterSize: "", bytes: 0)]
            }
            return [.init(name: "fresh-custom", parameterSize: "", bytes: 0)]
        })
        let library = LocalServerModelLibrary()

        library.refresh(preset: .llamaOrMLX, endpoint: sharedEndpoint, using: access)
        for _ in 0..<100 where !firstStarted.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        library.refresh(preset: .custom, endpoint: sharedEndpoint, using: access)
        #expect(library.models == nil)
        for _ in 0..<100 where !library.hasChecked {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(library.models?.map(\.name) == ["fresh-custom"])

        finishFirst.finish()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(library.models?.map(\.name) == ["fresh-custom"])
    }

    @Test
    func cancelStopsInFlightProbeAndDropsLateResult() async throws {
        let endpoint = try #require(LocalOpenAIServerPreset.lmStudio.defaultEndpoint)
        let started = Mutex(false)
        let (release, finish) = AsyncStream.makeStream(of: Void.self)
        let access = LocalServerModelsAccess(models: { _, _ in
            started.withLock { $0 = true }
            for await _ in release {}
            return [.init(name: "late-model", parameterSize: "", bytes: 0)]
        })
        let library = LocalServerModelLibrary()

        library.refresh(preset: .lmStudio, endpoint: endpoint, using: access)
        for _ in 0..<100 where !started.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        library.cancel()
        #expect(!library.isChecking)
        finish.finish()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(library.models == nil)
        #expect(!library.hasChecked)
    }

}

@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct LocalServerCustomURLCommitTests {
    @Test
    func invalidCustomURLCommitClearsSavedURL() throws {
        let suite = ScratchDefaults("LocalServerCustomURLCommitTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: [],
            defaults: suite.defaults,
            environment: .disposable(permissionsAreMissing: false))
        feature.commitCustomLocalServerURL("http://127.0.0.1:9000/v1")
        #expect(feature.polishLocalServerCustomURL == "http://127.0.0.1:9000/v1")

        feature.commitCustomLocalServerURL("https://api.example.com/v1")
        #expect(feature.polishLocalServerCustomURL.isEmpty)
        #expect(DictationPolishEngine.localServerEndpoint(for: .custom, in: suite.defaults) == nil)
    }

    @Test
    func leavingTheFieldSavesAValidDraftAndNeverErasesTheSavedURL() throws {
        let suite = ScratchDefaults("LocalServerCustomURLLeaveTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: [],
            defaults: suite.defaults,
            environment: .disposable(permissionsAreMissing: false))
        // With nothing saved, the invalid text stays so its error can show.
        #expect(feature.leaveCustomLocalServerURL(draft: "http://127.0.0.") == "http://127.0.0.")
        #expect(feature.polishLocalServerCustomURL.isEmpty)

        let saved = "http://127.0.0.1:9000/v1"
        #expect(feature.leaveCustomLocalServerURL(draft: "http://127.0.0.1:9000") == saved)
        #expect(feature.polishLocalServerCustomURL == saved)

        for draft in ["http://127.0.0.", "https://api.example.com/v1", ""] {
            #expect(feature.leaveCustomLocalServerURL(draft: draft) == saved)
            #expect(feature.polishLocalServerCustomURL == saved)
        }
    }

    @Test
    func onlyClosingSettingsSavesTheURLBeingEdited() async throws {
        let suite = ScratchDefaults("LocalServerCustomURLCloseTests")
        defer { suite.remove() }
        let feature = try DictationFeature(
            usesTemporaryStore: true,
            arguments: [],
            defaults: suite.defaults,
            environment: .disposable(permissionsAreMissing: false))
        let saved = "http://127.0.0.1:9000/v1"
        feature.commitCustomLocalServerURL(saved)
        let settings = Self.window(LocalServerPolishSettings(dictation: feature, preset: .custom))
        let other = Self.window(Text(verbatim: "History"))
        defer { settings.contentView = nil }
        settings.contentView?.layoutSubtreeIfNeeded()
        let field = try #require(Self.textField(in: settings.contentView))
        for _ in 0..<100 where field.stringValue != saved { try await Task.sleep(for: .milliseconds(5)) }
        #expect(field.stringValue == saved)

        #expect(settings.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        editor.selectAll(nil)
        editor.insertText("http://127.0.0.1:91")
        try await Task.sleep(for: .milliseconds(50))

        other.close()
        try await Task.sleep(for: .milliseconds(50))
        #expect(feature.polishLocalServerCustomURL == saved)
        #expect(field.stringValue == "http://127.0.0.1:91")

        feature.settingsWindowClosed()
        #expect(feature.polishLocalServerCustomURL == "http://127.0.0.1:91/v1")
    }

    private static func window(_ view: some View) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view.frame(width: 500, height: 200)))
        window.isReleasedWhenClosed = false
        return window
    }

    private static func textField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }
}

@Suite(.serialized, .exclusiveArgumentDomain)
@MainActor
struct LocalServerAcceptanceTests {
    @Test
    func decliningKeepsTheServerAndAcceptingOnceCoversTheOthers() async throws {
        let suite = ScratchDefaults("LocalServerAcceptanceTests")
        defer { suite.remove() }
        let asked = Mutex<[LocalOpenAIServerPreset]>([])
        var environment = DictationFeatureEnvironment.disposable(permissionsAreMissing: false)
        environment.localServer = LocalServerModelsAccess(models: { preset, _ in
            asked.withLock { $0.append(preset) }
            return []
        })
        let feature = try DictationFeature(
            usesTemporaryStore: true, arguments: [], defaults: suite.defaults, environment: environment)

        for preset in [LocalOpenAIServerPreset.lmStudio, .llamaOrMLX, .custom] {
            #expect(!feature.choosePolishLocalServer(preset))
            #expect(feature.polishLocalServerPreset == .ollama)
        }
        #expect(feature.choosePolishLocalServer(.ollama))

        // A stored server nobody accepted is not even asked for its models.
        feature.store([DictationPolishEngine.localServerPresetKey: LocalOpenAIServerPreset.lmStudio.rawValue])
        feature.refreshLocalServerModels()
        #expect(feature.polishLocalServerPreset == .ollama)
        #expect(!feature.localServerLibrary.isChecking)

        feature.acceptPolishLocalServer(.lmStudio)
        #expect(feature.polishLocalServerPreset == .lmStudio)
        feature.refreshLocalServerModels()
        for _ in 0..<100 where !feature.localServerLibrary.hasChecked {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(asked.withLock { $0 } == [.lmStudio])
        #expect(feature.choosePolishLocalServer(.llamaOrMLX))
        #expect(feature.polishLocalServerPreset == .llamaOrMLX)
    }
}
