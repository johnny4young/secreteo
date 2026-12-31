import Foundation

/// The session's capture claim. Polish at Stop ends it before asking a local model, and the
/// session's own end is then a no-op. Only Macs with at least
/// `DictationModelMemory.liveCapturePolishFloorBytes` may polish while it is held.
@MainActor
final class DictationCaptureOwnership {
    private var finish: (() -> Void)?

    init(finish: @escaping () -> Void) {
        self.finish = finish
    }

    func end() {
        finish?()
        finish = nil
    }
}
