import DictationKit
import Foundation

extension DictationFeature {
    var canResetSharedDictionary: Bool {
        isSharedDictionaryEnabled && sharedDictionary.status == .unavailable(.corruptFile)
    }

    /// Sets the damaged shared file aside, then syncs as if it had been removed, which publishes the local lists.
    func resetSharedDictionary() async {
        guard canResetSharedDictionary else { return }
        let finished = pendingWrites.begin()
        defer { finished() }
        let store = sharedDictionary.store
        let generation = sharedDictionary.generation
        let capturedGeneration = generation.current
        let failure = await Task.detached(priority: .userInitiated) {
            store.setDamagedFileAside(isActive: { generation.current == capturedGeneration })
        }.value
        guard isSharedDictionaryEnabled, generation.current == capturedGeneration else { return }
        switch failure {
        case nil:
            await scheduleSharedDictionarySync()?.value
        case .lockBusy:
            sharedDictionary.status = .unavailable(.lockBusy)
            retrySharedDictionarySync()
        case .corruptFile:
            // The folder or its lock is what cannot be used, and a reset does not touch those.
            sharedDictionary.status = .unavailable(.ioError)
        case .some(let reason):
            sharedDictionary.status = .unavailable(reason)
        }
    }
}
