import SwiftUI

/// The capsule family's surface: glass by default, or solid when chosen in Settings.
enum DictationPanelSurface: String, Equatable, Sendable {
    case glass
    case solid

    static let defaultsKey = "dictationPanelSurface"

    static func current(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .glass
    }

    static func isOpaque(
        preferSolid: Bool, reduceTransparency: Bool, contrast: ColorSchemeContrast
    ) -> Bool {
        preferSolid || reduceTransparency || contrast == .increased
    }

    /// Reads the signal, so an open panel follows a change made in Settings.
    @MainActor
    static func isOpaque(reduceTransparency: Bool, contrast: ColorSchemeContrast) -> Bool {
        _ = DictationPreferenceSignal.shared.revision
        return isOpaque(preferSolid: current() == .solid, reduceTransparency: reduceTransparency, contrast: contrast)
    }
}
