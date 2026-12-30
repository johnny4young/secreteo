import Darwin
import Foundation
import Synchronization
import LiveSpeech
import LocalModelStore

/// The models a dictation uses. A disposable launch has none, except a UI test fixture.
struct DictationModels: Sendable {
    enum Part: CaseIterable, Sendable {
        case speech
        case speechDetector
        /// Installed only when the person chooses it.
        case speechUltra

        /// What dictation needs before it can start.
        static let required: [Self] = [.speech, .speechDetector]
    }

    /// Hashes the files, unless they are unchanged since a hash in this process.
    var isVerified: @Sendable (Part) async -> Bool
    /// Whether the files look as they did after a hash on an earlier launch. Reads no contents.
    var wasVerified: @Sendable (Part) async -> Bool
    var remember: @Sendable (Part, _ isVerified: Bool) async -> Void
    /// Reports how many of the part's bytes are in place, which a resumed download starts above zero.
    var install: @Sendable (Part, _ placedBytes: @escaping @Sendable (Int) -> Void) async throws -> Void
    /// The pinned size, so a small part counts for little in the overall progress.
    var size: @Sendable (Part) -> Int
    /// Retires this app's claims on models it no longer pins and clears what nobody needs.
    /// `Part` is that list, so every model this app installs must be a case of it.
    var collectUnused: @Sendable () async -> Void
    /// Writes this app's claim on verified files another app installed. Never downloads.
    var adopt: @Sendable (Part) async -> Bool = { _ in true }
    /// This app's models in the shared folder and the apps that keep them.
    var inventory: @Sendable () async -> [DictationModelEntry] = { [] }
    /// Drops only this app's claim. The files stay while another app keeps them.
    var release: @Sendable (_ key: String) async throws -> DictationModelRemoval = { _ in .removed }
    /// Fires when any process changes the shared folder.
    var changes: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
    /// The folder name the store gives a part, to match it with a listed model.
    var key: @Sendable (Part) -> String = { _ in "" }
    /// Whether an install now would take every file of the part from Portavoz's folder. Hashes the folder.
    var comesFromPortavoz: @Sendable (Part) async -> Bool = { _ in false }
    /// Whether this launch installed every file of the part from Portavoz's folder.
    var wasCopiedFromPortavoz: @Sendable (Part) -> Bool = { _ in false }

    /// Throws the first failure, so the caller can say what went wrong.
    /// `progress` gets the share of the missing bytes in place, from 0 to 1, once per whole percent:
    /// the store reports every chunk, and the bar shows no finer steps.
    func installMissing(
        _ parts: [Part] = Part.required, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        var missing: [Part] = []
        for part in parts where await !isVerified(part) {
            missing.append(part)
        }
        let total = missing.reduce(0) { $0 + size($1) }
        var done = 0
        let lastPercent = Mutex(-1)
        for part in missing {
            let before = done
            try await install(part) { placed in
                guard total > 0 else { return }
                let fraction = min(Double(before + placed) / Double(total), 1)
                let percent = Int(fraction * 100)
                guard lastPercent.withLock({ last in
                    defer { last = max(last, percent) }
                    return percent > last
                }) else { return }
                progress(fraction)
            }
            done += size(part)
        }
    }

    /// Portavoz before the shared store keeps the same pinned files here. The store only clones
    /// from it, and only files that hash right.
    static var portavozModels: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Portavoz/Models", isDirectory: true)
    }

    /// `manifests` lets a test pin files it can write; the app keeps the catalog's.
    static func live(
        store: LocalModelStore, defaults: UserDefaults, seedRoot: URL,
        manifests: @escaping @Sendable (Part) -> ModelManifest = \.manifest
    ) -> Self {
        // UserDefaults is thread-safe.
        nonisolated(unsafe) let defaults = defaults
        @Sendable func fingerprint(_ part: Part) async -> String? {
            guard let directory = try? await store.directory(for: manifests(part)) else { return nil }
            return VerifiedModelRecord.fingerprint(of: manifests(part), in: directory)
        }
        let copied = CopiedParts()
        @Sendable func comesFromSeed(_ part: Part) async -> Bool {
            guard let payload = try? await store.directory(for: manifests(part)) else { return false }
            return PortavozSeed.suppliesEveryFile(of: manifests(part), seed: part.seed(in: seedRoot), payload: payload)
        }
        return Self(
            isVerified: { await store.verifiedInstallation(manifests($0)) != nil },
            wasVerified: { part in
                guard let known = defaults.string(forKey: part.recordKey) else { return false }
                return await fingerprint(part) == known
            },
            remember: { part, isVerified in
                let next = isVerified ? await fingerprint(part) : nil
                let changed = next == nil
                    ? defaults.object(forKey: part.recordKey) != nil
                    : defaults.string(forKey: part.recordKey) != next
                guard changed else { return }
                defaults.set(next, forKey: part.recordKey)
            },
            install: { part, placedBytes in
                // Read before the install, which is the only time the store's own files say nothing was there.
                let comesFromSeed = await comesFromSeed(part)
                let downloaded = try await install(
                    manifests(part), from: part.seed(in: seedRoot), into: store, placedBytes: placedBytes)
                if comesFromSeed, !downloaded { copied.parts.withLock { _ = $0.insert(part) } }
            },
            size: { manifests($0).totalSizeBytes },
            // Never worth failing a launch over, and the next launch tries again.
            collectUnused: {
                try? await store.reconcileClaims(keeping: Part.allCases.map(manifests))
                _ = try? await store.collectGarbage()
            },
            adopt: { part in
                guard await store.verifiedInstallation(manifests(part)) != nil else { return false }
                // Its own task, because a vetoed download cancels the task it runs on.
                let result = await Task { try await store.ensureAvailableWithoutDownloading(manifests(part)) }.result
                if case .success = result { return true }
                return false
            },
            inventory: { await listedModels(in: store, pinned: Part.allCases.map(manifests)) },
            release: { key in
                guard let part = Part.allCases.first(where: { manifests($0).shelfKey == key }) else {
                    throw DictationModelRemoval.Failure.notThisAppsModel
                }
                let outcome = DictationModelRemoval(try await store.remove(manifests(part)))
                defaults.set(nil, forKey: part.recordKey)
                return outcome
            },
            changes: { store.changes() },
            key: { manifests($0).shelfKey },
            comesFromPortavoz: { await comesFromSeed($0) },
            wasCopiedFromPortavoz: { part in copied.parts.withLock { $0.contains(part) } })
    }
}

extension DictationModels {
    /// What this build pins or still claims. The shared folder also holds other apps' own models.
    static func listedModels(in store: LocalModelStore, pinned: [ModelManifest]) async -> [DictationModelEntry] {
        let keys = Set(pinned.map(\.shelfKey))
        var listed: [DictationModelEntry] = []
        for entry in await store.inventory() where keys.contains(entry.key) || entry.isClaimedByThisConsumer {
            let ownName = await store.claimedName(entry.key, beside: pinned.first) ?? store.consumer.displayName
            listed.append(DictationModelEntry(entry, ownName: ownName))
        }
        return listed
    }
}

extension DictationModels {
    /// Returns whether any byte came over the network, from this process or one it waited for.
    fileprivate static func install(
        _ manifest: ModelManifest, from seed: URL, into store: LocalModelStore,
        placedBytes: @escaping @Sendable (Int) -> Void
    ) async throws -> Bool {
        let downloaded = Mutex(false)
        _ = try await store.ensureAvailable(manifest, seeds: [seed]) { event in
            switch event {
            case .downloading(let state):
                downloaded.withLock { $0 = true }
                placedBytes(state.completedBytes)
            case .waitingForOtherProcess(let completed, _):
                downloaded.withLock { $0 = true }
                placedBytes(completed)
            case .verifying: break
            }
        }
        return downloaded.withLock { $0 }
    }
}

private final class CopiedParts: Sendable {
    let parts = Mutex<Set<DictationModels.Part>>([])
}

extension DictationModels.Part {
    /// The folder Portavoz installs this part in, under `seedRoot`.
    func seed(in seedRoot: URL) -> URL {
        let folder = switch self {
        case .speech: "parakeet-tdt-0.6b-v3"
        case .speechDetector: "silero-vad-coreml"
        case .speechUltra: "parakeet-ultra"
        }
        return seedRoot.appendingPathComponent(folder, isDirectory: true)
    }

    var manifest: ModelManifest {
        switch self {
        case .speech: ModelCatalog.parakeetTdtV3
        case .speechDetector: ModelCatalog.sileroVAD
        case .speechUltra: ModelCatalog.parakeetUltra
        }
    }

    var recordKey: String {
        switch self {
        case .speech: "dictationVerifiedSpeechModel"
        case .speechDetector: "dictationVerifiedSpeechDetector"
        case .speechUltra: "dictationVerifiedSpeechUltra"
        }
    }
}

/// What a model's files looked like after a hash, kept between launches. It only decides what
/// to show while this launch's first hash runs: a load still needs the store's own verification.
enum VerifiedModelRecord {
    static func fingerprint(of manifest: ModelManifest, in directory: URL) -> String? {
        var paths = Set([""])
        for artifact in manifest.artifacts {
            paths.insert(artifact.path)
            var parent = (artifact.path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                paths.insert(parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        var lines = [manifest.digest]
        for path in paths.sorted() {
            let url = path.isEmpty ? directory : directory.appendingPathComponent(path)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            let modified = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
            let changed = "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
            lines.append("\(path) \(info.st_mode) \(info.st_ino) \(info.st_size) \(modified) \(changed)")
        }
        return lines.joined(separator: "\n")
    }
}
