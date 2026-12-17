import SwiftUI

/// Visual appearance of the floating dictation capsule and related panel surfaces.
enum DictationPanelSurface: String, Equatable, Sendable, CaseIterable {
    case glass
    case solid

    static let defaultsKey = "dictationPanelSurface"

    static func current(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .glass
    }

    var prefersSolidSurface: Bool { self == .solid }

    static func isOpaque(
        preferSolidSurface: Bool,
        reduceTransparency: Bool,
        contrast: ColorSchemeContrast
    ) -> Bool {
        preferSolidSurface || reduceTransparency || contrast == .increased
    }

    static func isOpaque(
        in defaults: UserDefaults = .standard,
        reduceTransparency: Bool,
        contrast: ColorSchemeContrast
    ) -> Bool {
        isOpaque(
            preferSolidSurface: current(in: defaults).prefersSolidSurface,
            reduceTransparency: reduceTransparency,
            contrast: contrast)
    }

    @MainActor
    static func resolveOpaque(
        override: Bool?,
        defaults: UserDefaults = .standard,
        reduceTransparency: Bool,
        contrast: ColorSchemeContrast
    ) -> Bool {
        if let override { return override }
        _ = DictationPreferenceSignal.shared.revision
        return isOpaque(in: defaults, reduceTransparency: reduceTransparency, contrast: contrast)
    }
}
