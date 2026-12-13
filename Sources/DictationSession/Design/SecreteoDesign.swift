import AppKit
import SwiftUI

/// One sRGB colour with its light and dark values, kept as numbers so tests can check contrast.
public struct SecreteoColor: Sendable, Equatable {
    public let light: UInt32
    public let dark: UInt32

    init(light: UInt32, dark: UInt32) {
        self.light = light
        self.dark = dark
    }

    init(_ both: UInt32) {
        self.init(light: both, dark: both)
    }

    public var nsColor: NSColor {
        let light = light, dark = dark
        if light == dark { return Self.make(light) }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? Self.make(dark) : Self.make(light)
        }
    }

    public var color: Color { Color(nsColor: nsColor) }

    static func make(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Ink and paper for the product; amber is the only colour, and it means your voice.
public enum SecreteoPalette {
    /// Buttons, links and selection: ink on paper, paper on ink.
    public static let accent = SecreteoColor(light: 0x1A1714, dark: 0xF7F1E8)
    /// What system controls take: a switch or a default button draws white on it, so dark is graphite, not paper.
    public static let tint = SecreteoColor(light: 0x1A1714, dark: 0x7A7168)
    /// Your voice and your caret. The same values as Portavoz.
    public static let amber = SecreteoColor(light: 0xE9A318, dark: 0xF4B63C)
    /// The foot of the voice light. Never text.
    public static let ember = SecreteoColor(0xF0703A)
    public static let verified = SecreteoColor(light: 0x1F6F5C, dark: 0x7FD1B9)
    public static let notSent = SecreteoColor(light: 0xB4233F, dark: 0xFF8FA3)
    public static let lacquer = SecreteoColor(0x0E0C0B)
    public static let window = SecreteoColor(light: 0xF4F2EE, dark: 0x121110)
    public static let text = SecreteoColor(light: 0x1A1714, dark: 0xF7F1E8)
    public static let secondaryText = SecreteoColor(light: 0x58514A, dark: 0xBFB4A8)
    public static let tertiaryText = SecreteoColor(light: 0x6A625A, dark: 0x9E9388)
    /// A card raised from the window.
    public static let card = SecreteoColor(light: 0xFFFFFF, dark: 0x1B1917)
    /// A recessed control on the window, such as the search field.
    public static let field = SecreteoColor(light: 0xE9E6E0, dark: 0x242120)
    /// Chart marks on a card, each at least 3:1 against it.
    public static let dayBar = SecreteoColor(light: 0x6E665E, dark: 0xA89D91)
    public static let emptyBar = SecreteoColor(light: 0x948B82, dark: 0x6F675F)
    /// Amber deep enough to read as a mark on a white card.
    public static let amberMark = SecreteoColor(light: 0xC27F00, dark: 0xF4B63C)
    /// Fills for the parts of a whole, strongest first; the last is the rest.
    public static let shareRamp = [
        accent, SecreteoColor(light: 0x58514A, dark: 0xBFB4A8), SecreteoColor(light: 0x8F867C, dark: 0x8F857A),
        SecreteoColor(light: 0xBDB6AD, dark: 0x5E5650), SecreteoColor(light: 0xDDD9D2, dark: 0x3F3A35)
    ]
    /// The Settings tab bar, and the well behind a picker or a segment.
    public static let bar = SecreteoColor(light: 0xEBE8E2, dark: 0x181615)
    public static let control = SecreteoColor(light: 0xE9E6E0, dark: 0x292623)
    /// The edge of the amber mark for the current step, dark enough to stand out from paper.
    public static let progressEdge = SecreteoColor(light: 0xAD7208, dark: 0xF4B63C)
    public static let segment = SecreteoColor(light: 0xFFFFFF, dark: 0x3F3A35)
    public static let segmentText = SecreteoColor(light: 0x1A1714, dark: 0xF7F1E8)
    public static let onAmber = SecreteoColor(0x2A1206)
    public static let keyCap = SecreteoColor(light: 0xFFFFFF, dark: 0x292623)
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
    public static let onAccent = SecreteoColor(light: 0xFFFFFF, dark: 0x1A1714)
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
    public static let hairline = SecreteoPalette.text.color.opacity(0.1)
    public static let keyEdge = SecreteoPalette.text.color.opacity(0.18)
    public static let accentWash = SecreteoPalette.accent.color.opacity(0.1)
    public static let onAccent = SecreteoPalette.onAccent.color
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
