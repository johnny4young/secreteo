import Foundation
import Polish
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
}
