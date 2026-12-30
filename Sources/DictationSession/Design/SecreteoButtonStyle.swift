import SwiftUI

public extension EnvironmentValues {
    /// Bumped when a reused popover closes, since SwiftUI never fires `onDisappear` on its hosted views.
    @Entry var secreteoHoverReset: Int = 0
}

/// What tints a control under the pointer: ink on paper, light on lacquer.
enum SecreteoWash {
    case ink, onAccent, light, dark

    var color: Color {
        switch self {
        case .ink: SecreteoDesign.text
        case .onAccent: SecreteoDesign.onAccent
        case .light: .white
        case .dark: SecreteoPalette.capsuleInk.color
        }
    }
}

/// How every button answers a press, the pointer and being disabled.
enum SecreteoButtonFeedback {
    static let disabledOpacity = 0.45
    static let pressedScale: CGFloat = 0.97
    static let hoverWash = 0.07

    /// A text link dims under the pointer instead of taking a wash; only full ink stays readable dimmed.
    static func opacity(isEnabled: Bool, isPressed: Bool, isHovered: Bool, dimsOnHover: Bool) -> Double {
        guard isEnabled else { return disabledOpacity }
        if isPressed { return dimsOnHover ? 0.6 : 0.8 }
        return dimsOnHover && isHovered ? 0.75 : 1
    }

    static func scale(isPressed: Bool, reduceMotion: Bool) -> CGFloat {
        isPressed && !reduceMotion ? pressedScale : 1
    }

    static func wash(isEnabled: Bool, isHovered: Bool) -> Double {
        isEnabled && isHovered ? hoverWash : 0
    }
}

/// Tracks the pointer and lays the shared feedback over a button's face.
struct SecreteoButtonResponse: ViewModifier {
    let isPressed: Bool
    /// Nil for a text link: it dims instead, and does not shrink.
    var wash: SecreteoWash?
    var outline = AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    /// How far the wash reaches past a face that has no padding of its own.
    var outset: CGFloat = 0
    /// Off for a face that shows progress while it cannot be pressed.
    var dimsWhenDisabled = true
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.secreteoHoverReset) private var hoverReset

    func body(content: Content) -> some View {
        let quick = SecreteoMotion.quick.animation(reduceMotion: reduceMotion)
        content
            .overlay {
                if let wash {
                    outline
                        .fill(wash.color.opacity(
                            SecreteoButtonFeedback.wash(isEnabled: isEnabled, isHovered: isHovered)))
                        .padding(-outset)
                        .allowsHitTesting(false)
                }
            }
            .opacity(SecreteoButtonFeedback.opacity(
                isEnabled: isEnabled || !dimsWhenDisabled, isPressed: isPressed, isHovered: isHovered,
                dimsOnHover: wash == nil))
            .scaleEffect(
                wash == nil ? 1 : SecreteoButtonFeedback.scale(isPressed: isPressed, reduceMotion: reduceMotion))
            .onHover { isHovered = $0 }
            // A closing popover never reports the pointer leaving, and a reused one never fires onDisappear.
            .onDisappear { isHovered = false }
            .onChange(of: hoverReset) { _, _ in isHovered = false }
            .animation(quick, value: isHovered)
            .animation(quick, value: isPressed)
    }
}

/// The product's button: one filled primary at most on a surface, the rest quieter.
struct SecreteoButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }

    enum Size {
        case regular, compact, small

        var type: SecreteoType {
            switch self {
            case .regular: .callout
            case .compact: .body
            case .small: .footnote
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .regular: 18
            case .compact: 14
            case .small: 12
            }
        }

        /// Nil for the small button, which keeps one fixed height beside chips.
        var verticalPadding: CGFloat? {
            switch self {
            case .regular: 8
            case .compact: 6
            case .small: nil
            }
        }

        var radius: CGFloat { self == .small ? 9 : 10 }
    }

    /// Paper follows the system appearance; lacquer is the always-dark capsule family.
    enum Surface { case paper, lacquer }

    nonisolated static let smallHeight: CGFloat = 28

    var kind = Kind.secondary
    var size = Size.compact
    var surface = Surface.paper

    func makeBody(configuration: Configuration) -> some View {
        Face(style: self, configuration: configuration)
    }

    var ink: Color {
        switch (surface, kind) {
        case (.paper, .primary): SecreteoDesign.onAccent
        case (.paper, _): SecreteoDesign.text
        case (.lacquer, .primary): SecreteoPalette.capsulePrimaryText.color
        case (.lacquer, .secondary): SecreteoPalette.capsuleText.color
        case (.lacquer, .quiet): SecreteoPalette.capsuleSecondaryText.color
        }
    }

    var wash: SecreteoWash {
        switch (surface, kind) {
        case (.paper, .primary): .onAccent
        case (.paper, _): .ink
        case (.lacquer, .primary): .dark
        case (.lacquer, _): .light
        }
    }

    private var fill: AnyShapeStyle {
        switch (surface, kind) {
        case (_, .quiet): AnyShapeStyle(.clear)
        case (.paper, .primary): AnyShapeStyle(SecreteoDesign.accent)
        case (.paper, .secondary): AnyShapeStyle(SecreteoDesign.card)
        case (.lacquer, .primary):
            AnyShapeStyle(LinearGradient(
                colors: [SecreteoPalette.capsulePrimaryTop.color, SecreteoPalette.capsulePrimaryBottom.color],
                startPoint: .top, endPoint: .bottom))
        case (.lacquer, .secondary): AnyShapeStyle(.white.opacity(0.09))
        }
    }

    private struct Face: View {
        let style: SecreteoButtonStyle
        let configuration: Configuration
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.size.radius, style: .continuous)
            label
                .font(.secreteo(style.size.type, .semibold))
                .foregroundStyle(style.ink)
                .padding(.horizontal, style.size.horizontalPadding)
                .background(style.fill, in: shape)
                .overlay {
                    if style.kind == .secondary {
                        shape.strokeBorder(border, lineWidth: borderWidth).allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
                .modifier(SecreteoButtonResponse(
                    isPressed: configuration.isPressed, wash: style.wash, outline: AnyShape(shape)))
        }

        @ViewBuilder private var label: some View {
            if let padding = style.size.verticalPadding {
                configuration.label.padding(.vertical, padding)
            } else {
                configuration.label
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: SecreteoButtonStyle.smallHeight)
            }
        }

        private var border: Color {
            style.surface == .paper ? SecreteoDesign.controlBorder : .white.opacity(0.13)
        }

        private var borderWidth: CGFloat {
            style.surface == .paper ? SecreteoDesign.borderWidth(contrast) : 1
        }
    }
}

extension ButtonStyle where Self == SecreteoButtonStyle {
    static func secreteo(
        _ kind: SecreteoButtonStyle.Kind = .secondary, size: SecreteoButtonStyle.Size = .compact,
        on surface: SecreteoButtonStyle.Surface = .paper
    ) -> SecreteoButtonStyle {
        SecreteoButtonStyle(kind: kind, size: size, surface: surface)
    }
}

/// A text action inside a row, underlined since ink alone reads as a label.
/// Prominent, it is the filled pill of the one thing to do next.
struct SecreteoLinkStyle: ButtonStyle {
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .underline(!isProminent)
            .foregroundStyle(isProminent ? SecreteoDesign.onAccent : SecreteoDesign.accent)
            .padding(.horizontal, isProminent ? 9 : 0)
            .padding(.vertical, isProminent ? 3 : 0)
            .background(isProminent ? SecreteoDesign.accent : .clear, in: Capsule())
            .contentShape(isProminent ? AnyShape(Capsule()) : AnyShape(Rectangle()))
            .modifier(SecreteoButtonResponse(
                isPressed: configuration.isPressed, wash: isProminent ? .onAccent : nil,
                outline: AnyShape(Capsule())))
    }
}

/// The shared feedback alone, for a button that draws its own face.
struct SecreteoPressStyle: ButtonStyle {
    var wash = SecreteoWash.ink
    var outline = AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    var outset: CGFloat = 0
    var dimsWhenDisabled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(SecreteoButtonResponse(
            isPressed: configuration.isPressed, wash: wash, outline: outline, outset: outset,
            dimsWhenDisabled: dimsWhenDisabled))
    }
}

extension ButtonStyle where Self == SecreteoPressStyle {
    static func secreteoPress(
        _ wash: SecreteoWash = .ink, radius: CGFloat = 8, outset: CGFloat = 0
    ) -> SecreteoPressStyle {
        SecreteoPressStyle(
            wash: wash, outline: AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous)),
            outset: outset)
    }

    static func secreteoPressCapsule(_ wash: SecreteoWash) -> SecreteoPressStyle {
        SecreteoPressStyle(wash: wash, outline: AnyShape(Capsule()))
    }
}
