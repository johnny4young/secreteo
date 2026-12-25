import AppKit
import SwiftUI

/// The sizes sans text is set in. Symbols and the serif keep their own.
public enum SecreteoType: CGFloat, CaseIterable, Sendable {
    case micro = 10
    case caption = 11
    case footnote = 12
    case body = 13
    case callout = 14
    case headline = 15
    case reading = 16
    case lead = 17
    case display = 20

    public var size: CGFloat { rawValue }

    public func font(_ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size, weight: weight, design: design)
    }

    /// The same face, for code that measures text before it is drawn.
    func nsFont(_ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }
}

extension Font {
    public static func secreteo(
        _ step: SecreteoType, _ weight: Font.Weight = .regular, design: Font.Design = .default
    ) -> Font {
        step.font(weight, design: design)
    }
}

/// A label over a group, in small tracked capitals.
private struct SecreteoEyebrow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.secreteo(.micro, .medium, design: .monospaced))
            .tracking(1.2)
            .textCase(.uppercase)
            .foregroundStyle(SecreteoDesign.tertiaryText)
    }
}

extension View {
    public func secreteoEyebrow() -> some View { modifier(SecreteoEyebrow()) }
}
