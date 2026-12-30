import CryptoKit
import Foundation
import LocalModelStore

extension DictationModels {
    /// Synthetic models in a disposable store: one this app keeps alone, one it shares with a
    /// fixture app, one third-party model kept only by Portavoz (which must stay hidden), and an
    /// optional Ultra model that can be downloaded on demand.
    static func shelf(store: LocalModelStore, root: URL) -> Self {
        let seeded = Task { try? await ShelfFixture.seed(store, root: root) }
        return Self(
            isVerified: { part in
                _ = await seeded.value
                guard part == .speechUltra else { return true }
                return await store.verifiedInstallation(ShelfFixture.ultraManifest) != nil
            },
            wasVerified: { $0 != .speechUltra },
            remember: { _, _ in },
            install: { part, placedBytes in
                _ = await seeded.value
                guard part == .speechUltra else { return }
                try await ShelfFixture.installUltra(store)
                placedBytes(ShelfFixture.ultraBytes.count)
            },
            size: { $0 == .speechUltra ? ShelfFixture.ultraBytes.count : 1 },
            collectUnused: {},
            inventory: {
                _ = await seeded.value
                let known = Set(ShelfFixture.ownManifests.map(\.shelfKey))
                return await store.inventory()
                    .filter { known.contains($0.key) || $0.isClaimedByThisConsumer }
                    .map { DictationModelEntry($0, ownName: store.consumer.displayName) }
            },
            release: { key in
                guard let manifest = ShelfFixture.ownManifests.first(where: { $0.shelfKey == key }) else {
                    throw DictationModelRemoval.Failure.notThisAppsModel
                }
                return DictationModelRemoval(try await store.remove(manifest))
            },
            changes: { store.changes() },
            key: { part in
                switch part {
                case .speech: ShelfFixture.manifests[0].shelfKey
                case .speechDetector: ShelfFixture.manifests[1].shelfKey
                case .speechUltra: ShelfFixture.ultraManifest.shelfKey
                }
            })
    }
}

private enum ShelfFixture {
    static let files: [(id: String, name: String, bytes: Data)] = [
        ("sample-speech", "Sample Speech Model", Data(repeating: 7, count: 48_000)),
        ("sample-detector", "Sample Voice Detector", Data(repeating: 9, count: 16_000))
    ]
    static let ultraBytes = Data(repeating: 11, count: 64_000)
    static let portavozOnlyBytes = Data(repeating: 13, count: 32_000)

    static let manifests: [ModelManifest] = files.map { file in
        manifest(id: file.id, name: file.name, bytes: file.bytes)
    }

    static let ultraManifest: ModelManifest = manifest(
        id: "sample-ultra", name: "Parakeet Ultra (CoreML)", bytes: ultraBytes)

    static let portavozOnlyManifest: ModelManifest = manifest(
        id: "portavoz-only-llm", name: "Portavoz Local LLM (MLX)", bytes: portavozOnlyBytes)

    static let ownManifests: [ModelManifest] = manifests + [ultraManifest]

    private static func manifest(id: String, name: String, bytes: Data) -> ModelManifest {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return ModelManifest(
            id: id, displayName: name, resolveBase: URL(string: "https://example.invalid")!,
            revision: "fixture",
            artifacts: [ModelArtifact(path: "model.bin", sha256: digest, sizeBytes: bytes.count)],
            minimumRAMGB: 1, license: "MIT")
    }

    static func installUltra(_ store: LocalModelStore) async throws {
        let seeds = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: seeds) }
        try FileManager.default.createDirectory(at: seeds, withIntermediateDirectories: true)
        try ultraBytes.write(to: seeds.appendingPathComponent("model.bin"))
        try await store.ensureAvailable(ultraManifest, seeds: [seeds])
    }

    static func seed(_ store: LocalModelStore, root: URL) async throws {
        let seeds = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: seeds) }
        let other = try LocalModelStore(
            location: .directory(root),
            consumer: StoreConsumer(bundleID: "com.example.shelf-fixture", displayName: "Portavoz"))
        for (file, manifest) in zip(files, manifests) {
            let folder = seeds.appendingPathComponent(file.id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try file.bytes.write(to: folder.appendingPathComponent("model.bin"))
            try await store.ensureAvailable(manifest, seeds: [folder])
        }
        try await other.ensureAvailable(manifests[0], seeds: [seeds.appendingPathComponent(files[0].id)])
        let foreignFolder = seeds.appendingPathComponent(portavozOnlyManifest.id, isDirectory: true)
        try FileManager.default.createDirectory(at: foreignFolder, withIntermediateDirectories: true)
        try portavozOnlyBytes.write(to: foreignFolder.appendingPathComponent("model.bin"))
        try await other.ensureAvailable(portavozOnlyManifest, seeds: [foreignFolder])
    }
}
