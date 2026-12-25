import SwiftUI

/// Where setup stands, as the product's parentheses around one mark per step.
struct OnboardingProgress: View {
    let step: Int
    let count: Int

    var body: some View {
        HStack(spacing: 9) {
            bracket("(")
            ForEach(0..<count, id: \.self) { index in
                if index == step {
                    // Amber alone is too pale on paper; its edge carries the contrast.
                    RoundedRectangle(cornerRadius: 4)
                        .fill(SecreteoDesign.amber)
                        .strokeBorder(SecreteoPalette.progressEdge.color, lineWidth: 1.5)
                        .frame(width: 26, height: 8)
                        .shadow(color: SecreteoDesign.amber.opacity(0.7), radius: 5)
                } else if index < step {
                    Circle().fill(SecreteoDesign.accent).frame(width: 8, height: 8)
                } else {
                    // Hollow, so a step ahead differs from one done by more than colour.
                    Circle().strokeBorder(SecreteoDesign.secondaryText, lineWidth: 1.5).frame(width: 8, height: 8)
                }
            }
            bracket(")")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("Step %d of %d", step + 1, count))
        .accessibilityIdentifier("onboarding-progress")
    }

    private func bracket(_ mark: String) -> some View {
        Text(verbatim: mark)
            .font(.secreteoSerif(24))
            .foregroundStyle(SecreteoDesign.secondaryText)
            // The serif's parenthesis hangs below the marks it holds.
            .offset(y: -2)
    }
}

/// A serif title whose last word leans.
struct OnboardingTitle: View {
    let title: String
    let identifier: String

    var body: some View {
        let parts = Self.split(title)
        let lead = Text(parts.lead).font(.secreteoSerif(46)).foregroundStyle(SecreteoDesign.text)
        let emphasis = Text(parts.emphasis)
            .font(.secreteoSerif(46, italic: true))
            .foregroundStyle(SecreteoDesign.accent)
        Text("\(lead)\(emphasis)")
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }

    /// The lead keeps its trailing space, so the two parts join back into the title.
    nonisolated static func split(_ title: String) -> (lead: String, emphasis: String) {
        guard let space = title.lastIndex(of: " ") else { return ("", title) }
        let cut = title.index(after: space)
        return (String(title[..<cut]), String(title[cut...]))
    }
}

private struct OnboardingCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .background(SecreteoDesign.card, in: shape)
            .overlay {
                shape.strokeBorder(SecreteoDesign.hairline, lineWidth: SecreteoDesign.borderWidth(contrast))
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// A white card on the paper window, with a hairline instead of a shadow.
    func onboardingCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(OnboardingCardModifier(cornerRadius: cornerRadius))
    }
}
