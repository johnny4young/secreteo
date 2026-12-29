import AppKit
import SwiftUI

/// One sRGB colour with its light and dark values, kept as numbers so tests can check contrast.
public struct SecreteoColor: Sendable, Equatable {
    public let light: UInt32
    public let dark: UInt32
    public let highContrastLight: UInt32
    public let highContrastDark: UInt32

    init(light: UInt32, dark: UInt32, highContrastLight: UInt32? = nil, highContrastDark: UInt32? = nil) {
        self.light = light
        self.dark = dark
        self.highContrastLight = highContrastLight ?? light
        self.highContrastDark = highContrastDark ?? dark
    }

    init(_ both: UInt32) {
        self.init(light: both, dark: both)
    }

    public var nsColor: NSColor {
        nsColor(alpha: 1)
    }

    public var color: Color { Color(nsColor: nsColor) }

    public func nsColor(alpha: CGFloat, highContrastAlpha: CGFloat? = nil) -> NSColor {
        nsColor(alpha: alpha, highContrastAlpha: highContrastAlpha) {
            NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        }
    }

    func nsColor(
        alpha: CGFloat,
        highContrastAlpha: CGFloat? = nil,
        isIncreasedContrast: @escaping @Sendable () -> Bool
    ) -> NSColor {
        let light = light, dark = dark
        let highContrastLight = highContrastLight, highContrastDark = highContrastDark
        let resolvedHCAlpha = highContrastAlpha ?? alpha
        if light == dark && highContrastLight == highContrastDark && light == highContrastLight
            && alpha == resolvedHCAlpha {
            return Self.make(light, alpha: alpha)
        }
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            // AppKit collapses .accessibilityHighContrast* when the OS toggle is off, so check both.
            let isHighContrast = Self.isHighContrastAppearance(appearance) || isIncreasedContrast()
            let resolvedAlpha = isHighContrast ? resolvedHCAlpha : alpha
            let resolvedHex = switch (isDark, isHighContrast) {
            case (false, false): light
            case (true, false): dark
            case (false, true): highContrastLight
            case (true, true): highContrastDark
            }
            return Self.make(resolvedHex, alpha: resolvedAlpha)
        }
    }

    private static func isHighContrastAppearance(_ appearance: NSAppearance) -> Bool {
        switch appearance.name {
        case .accessibilityHighContrastAqua,
             .accessibilityHighContrastDarkAqua,
             .accessibilityHighContrastVibrantLight,
             .accessibilityHighContrastVibrantDark:
            true
        default:
            false
        }
    }

    public func color(alpha: CGFloat, highContrastAlpha: CGFloat? = nil) -> Color {
        Color(nsColor: nsColor(alpha: alpha, highContrastAlpha: highContrastAlpha))
    }

    static func make(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Ink and paper for the product; amber is the only colour, and it means your voice.
public enum SecreteoPalette {
    /// Buttons, links and selection: ink on paper, paper on ink.
    public static let accent = SecreteoColor(
        light: 0x1A1714, dark: 0xF7F1E8, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF)
    /// What system controls take: a switch or a default button draws white on it, so dark is graphite, not paper.
    public static let tint = SecreteoColor(
        light: 0x1A1714, dark: 0x7A7168, highContrastLight: 0x000000, highContrastDark: 0x7A7168)
    /// Your voice and your caret. The same values as Portavoz.
    public static let amber = SecreteoColor(light: 0xE9A318, dark: 0xF4B63C)
    /// The foot of the voice light. Never text.
    public static let ember = SecreteoColor(0xF0703A)
    public static let verified = SecreteoColor(
        light: 0x1F6F5C, dark: 0x7FD1B9, highContrastLight: 0x114E3F, highContrastDark: 0x9BE5CE)
    public static let notSent = SecreteoColor(
        light: 0xB4233F, dark: 0xFF8FA3, highContrastLight: 0x8F1129, highContrastDark: 0xFFB0BE)
    public static let lacquer = SecreteoColor(0x0E0C0B)
    public static let window = SecreteoColor(
        light: 0xF4F2EE, dark: 0x121110, highContrastLight: 0xF4F2EE, highContrastDark: 0x0B0A09)
    public static let text = SecreteoColor(
        light: 0x1A1714, dark: 0xF7F1E8, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF)
    public static let secondaryText = SecreteoColor(
        light: 0x58514A, dark: 0xBFB4A8, highContrastLight: 0x36312C, highContrastDark: 0xDFD6CC)
    public static let tertiaryText = SecreteoColor(
        light: 0x6A625A, dark: 0x9E9388, highContrastLight: 0x443E38, highContrastDark: 0xC7BCB0)
    /// A card raised from the window.
    public static let card = SecreteoColor(light: 0xFFFFFF, dark: 0x1B1917)
    /// A recessed control on the window, such as the search field.
    public static let field = SecreteoColor(
        light: 0xE9E6E0, dark: 0x242120, highContrastLight: 0xE2DDD5, highContrastDark: 0x2E2B28)
    /// Chart marks on a card, each at least 3:1 against it.
    public static let dayBar = SecreteoColor(
        light: 0x6E665E, dark: 0xA89D91, highContrastLight: 0x4B453F, highContrastDark: 0xC9BEB2)
    public static let emptyBar = SecreteoColor(
        light: 0x948B82, dark: 0x6F675F, highContrastLight: 0x6C645C, highContrastDark: 0x92887E)
    /// Amber deep enough to read as a mark on a white card.
    public static let amberMark = SecreteoColor(
        light: 0xC27F00, dark: 0xF4B63C, highContrastLight: 0x8F5B00, highContrastDark: 0xFFCA60)
    /// Fills for the parts of a whole, strongest first; the last is the rest.
    public static let shareRamp = [
        accent,
        SecreteoColor(light: 0x463F39, dark: 0xCFC4B8, highContrastLight: 0x2E2925, highContrastDark: 0xDFD6CC),
        SecreteoColor(light: 0x665E56, dark: 0xAA9E92, highContrastLight: 0x4B443E, highContrastDark: 0xBFB4A8),
        SecreteoColor(light: 0x80776E, dark: 0x897F75, highContrastLight: 0x645C55, highContrastDark: 0x9E9388),
        SecreteoColor(light: 0x948B82, dark: 0x6F675F, highContrastLight: 0x797067, highContrastDark: 0x877D74)
    ]
    /// The Settings tab bar, and the well behind a picker or a segment.
    public static let bar = SecreteoColor(
        light: 0xEBE8E2, dark: 0x181615, highContrastLight: 0xE4E0D8, highContrastDark: 0x181615)
    public static let control = SecreteoColor(
        light: 0xE9E6E0, dark: 0x292623, highContrastLight: 0xE2DDD5, highContrastDark: 0x2E2B28)
    /// The edge of the amber mark for the current step, dark enough to stand out from paper.
    public static let progressEdge = SecreteoColor(
        light: 0xAD7208, dark: 0xF4B63C, highContrastLight: 0x7A4E00, highContrastDark: 0xFFD175)
    public static let segment = SecreteoColor(
        light: 0xFFFFFF, dark: 0x3F3A35, highContrastLight: 0xFFFFFF, highContrastDark: 0x4A443E)
    public static let segmentText = SecreteoColor(
        light: 0x1A1714, dark: 0xF7F1E8, highContrastLight: 0x000000, highContrastDark: 0xFFFFFF)
    public static let onAmber = SecreteoColor(0x2A1206)
    public static let keyCap = SecreteoColor(
        light: 0xFFFFFF, dark: 0x292623, highContrastLight: 0xFFFFFF, highContrastDark: 0x2E2B28)
    /// Text on the always-dark capsule, whatever the system appearance.
    public static let capsuleText = SecreteoColor(0xF7F1E8)
    public static let capsuleSecondaryText = SecreteoColor(0xBFB4A8)
    public static let capsuleTertiaryText = SecreteoColor(0x9E9388)
    public static let capsuleVerified = SecreteoColor(0x7FD1B9)
    public static let capsuleNotSent = SecreteoColor(0xFF8FA3)
    /// A chip that names where the words go, and the paper button on a dark surface.
    public static let capsuleAccent = SecreteoColor(0xF7F1E8)
    /// The lit top of the capsule's gradient; lacquer is its foot.
    public static let capsuleHighlight = SecreteoColor(0x26211D)
    public static let capsuleAmber = SecreteoColor(0xF4B63C)
    /// Text on an amber key cap or a paper button on the capsule.
    public static let capsuleInk = SecreteoColor(0x2A1206)
    /// Text on a row filled with the accent.
    public static let onAccent = SecreteoColor(
        light: 0xFFFFFF, dark: 0x1A1714, highContrastLight: 0xFFFFFF, highContrastDark: 0x000000)
    /// The crest of the voice light.
    public static let capsuleVoiceCrest = SecreteoColor(0xFFE2A8)
    /// The ink edge that keeps the small indicator readable on any surface, and the foot of its bead.
    public static let asideOutline = SecreteoColor(0x100E0D)
    /// The small indicator's face when nothing was heard.
    public static let asideQuiet = SecreteoColor(0x9E9388)
    /// The one primary button on a capsule card, lit from above.
    public static let capsulePrimaryTop = SecreteoColor(0xFFFBF4)
    public static let capsulePrimaryBottom = SecreteoColor(0xE6DED2)
    public static let capsulePrimaryText = SecreteoColor(0x1A1714)
    /// Words the engine has heard but not confirmed.
    public static let capsuleProvisionalText = SecreteoColor(0xFFD8AA)
}

public enum SecreteoDesign {
    public static let accent = SecreteoPalette.accent.color
    public static let tint = SecreteoPalette.tint.color
    public static let amber = SecreteoPalette.amber.color
    public static let ember = SecreteoPalette.ember.color
    public static let verified = SecreteoPalette.verified.color
    public static let notSent = SecreteoPalette.notSent.color
    public static let windowBackground = SecreteoPalette.window.color
    public static let card = SecreteoPalette.card.color
    public static let field = SecreteoPalette.field.color
    public static let text = SecreteoPalette.text.color
    public static let secondaryText = SecreteoPalette.secondaryText.color
    public static let tertiaryText = SecreteoPalette.tertiaryText.color
    public static let settingsBar = SecreteoPalette.bar.color
    public static let control = SecreteoPalette.control.color
    public static let segment = SecreteoPalette.segment.color
    public static let segmentText = SecreteoPalette.segmentText.color
    public static let onAmber = SecreteoPalette.onAmber.color
    public static let keyCap = SecreteoPalette.keyCap.color
    public static let hairline = SecreteoPalette.text.color(alpha: 0.14, highContrastAlpha: 0.48)
    public static let keyEdge = SecreteoPalette.text.color(alpha: 0.22, highContrastAlpha: 0.65)
    public static let controlBorder = SecreteoPalette.text.color(alpha: 0.18, highContrastAlpha: 0.55)
    public static let selectedBorder = SecreteoPalette.accent.color(alpha: 0.28, highContrastAlpha: 0.85)
    public static let accentWash = SecreteoPalette.accent.color(alpha: 0.12, highContrastAlpha: 0.20)
    public static let diffAddedWash = SecreteoPalette.verified.color(alpha: 0.14, highContrastAlpha: 0.20)
    public static let diffRemovedWash = SecreteoPalette.notSent.color(alpha: 0.12, highContrastAlpha: 0.18)
    public static let notSentBorder = SecreteoPalette.notSent.color(alpha: 0.5, highContrastAlpha: 0.9)
    public static let onAccent = SecreteoPalette.onAccent.color

    /// The width of a hairline or control border, heavier under Increase Contrast.
    public static func borderWidth(_ contrast: ColorSchemeContrast) -> CGFloat {
        contrast == .increased ? 1.5 : 1
    }
}

/// Instrument Serif for titles, numerals and provisional words; New York when the font did not register.
public enum SecreteoSerif {
    static let regularName = "InstrumentSerif-Regular"
    static let italicName = "InstrumentSerif-Italic"

    /// Registration lasts for the process, so one lookup answers every render.
    public static let isBundledFontAvailable =
        NSFont(name: regularName, size: 12) != nil && NSFont(name: italicName, size: 12) != nil

    public static func font(size: CGFloat, italic: Bool = false) -> Font {
        if isBundledFontAvailable {
            return .custom(italic ? italicName : regularName, fixedSize: size)
        }
        let fallback = Font.system(size: size, design: .serif)
        return italic ? fallback.italic() : fallback
    }
}

extension Font {
    public static func secreteoSerif(_ size: CGFloat, italic: Bool = false) -> Font {
        SecreteoSerif.font(size: size, italic: italic)
    }
}
