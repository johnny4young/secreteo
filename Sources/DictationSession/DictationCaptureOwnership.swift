import Foundation

/// The session's capture claim. Polish at Stop ends it before asking a local model, and the
/// session's own end is then a no-op. Polish runs while it is held only when
/// `DictationSessionDependencies.mayPolishLive` allows it.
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
