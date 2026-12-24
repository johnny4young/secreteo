import AppKit
import Testing

@testable import DictationSession

struct SecreteoFoundationsTests {
    private typealias Feedback = SecreteoButtonFeedback
    private typealias Size = SecreteoButtonStyle.Size

    @Test
    func motionGrowsFromAnAnswerToAnEntrance() {
        let durations = [SecreteoMotion.quick, .standard, .gentle].map(\.duration)
        #expect(durations == durations.sorted())
        #expect(Set(durations).count == SecreteoMotion.allCases.count)
        #expect(durations.allSatisfy { $0 > 0 && $0 <= 0.4 })
    }

    @Test(arguments: SecreteoMotion.allCases)
    func reduceMotionLandsEveryChangeAtOnce(_ motion: SecreteoMotion) {
        #expect(motion.animation(reduceMotion: true) == nil)
        #expect(motion.animation(reduceMotion: false) != nil)
    }

    @Test
    func theTypeScaleRisesAndNeverGoesBelowTenPoints() {
        let sizes = SecreteoType.allCases.map(\.size)
        #expect(sizes == sizes.sorted())
        #expect(Set(sizes).count == sizes.count)
        #expect(sizes.allSatisfy { $0 >= 10 && $0 == $0.rounded() })
    }

    @Test(arguments: SecreteoType.allCases)
    func measuredTextUsesTheSizeItIsDrawnAt(_ step: SecreteoType) {
        #expect(step.nsFont(.semibold).pointSize == step.size)
    }

    @Test
    func aChipIsMeasuredInTheFaceItIsDrawnIn() {
        let label = "Polish"
        let text = (label as NSString)
            .size(withAttributes: [.font: SecreteoType.footnote.nsFont(.semibold)]).width.rounded(.up)
        #expect(
            SelectionRewriteLayout.chipWidth(for: label) == text + SelectionRewriteLayout.chipPadding * 2)
    }

    @Test
    func aDisabledButtonDimsOnceWhateverThePointerDoes() {
        for (pressed, hovered, dims) in [(false, false, false), (true, true, false), (true, true, true)] {
            #expect(
                Feedback.opacity(isEnabled: false, isPressed: pressed, isHovered: hovered, dimsOnHover: dims)
                    == Feedback.disabledOpacity)
        }
        #expect(Feedback.wash(isEnabled: false, isHovered: true) == 0)
    }

    @Test
    func aFilledButtonTakesAWashAndABareOneDims() {
        #expect(Feedback.wash(isEnabled: true, isHovered: true) == Feedback.hoverWash)
        #expect(Feedback.wash(isEnabled: true, isHovered: false) == 0)
        #expect(Feedback.opacity(isEnabled: true, isPressed: false, isHovered: true, dimsOnHover: false) == 1)
        let hovered = Feedback.opacity(isEnabled: true, isPressed: false, isHovered: true, dimsOnHover: true)
        let pressed = Feedback.opacity(isEnabled: true, isPressed: true, isHovered: true, dimsOnHover: true)
        #expect(pressed < hovered && hovered < 1)
        #expect(Feedback.opacity(isEnabled: true, isPressed: true, isHovered: false, dimsOnHover: false) < 1)
    }

    @Test
    func aPressShrinksOnlyWhenMotionIsAllowed() {
        #expect(Feedback.scale(isPressed: true, reduceMotion: false) == Feedback.pressedScale)
        #expect(Feedback.scale(isPressed: true, reduceMotion: true) == 1)
        #expect(Feedback.scale(isPressed: false, reduceMotion: false) == 1)
    }

    @Test
    func buttonSizesStepDownTogether() {
        let sizes: [Size] = [.regular, .compact, .small]
        #expect(sizes.map(\.type.size) == [14, 13, 12])
        #expect(sizes.map(\.horizontalPadding) == sizes.map(\.horizontalPadding).sorted(by: >))
        #expect(Size.small.verticalPadding == nil)
        #expect(SelectionRewriteLayout.buttonHeight == SecreteoButtonStyle.smallHeight)
        #expect(SelectionRewriteLayout.chipHeight == SecreteoButtonStyle.smallHeight)
    }

    @Test(arguments: [
        ("secondary on a card", SecreteoPalette.text.light, SecreteoPalette.card.light, SecreteoPalette.text.light),
        ("secondary on a dark card", SecreteoPalette.text.dark, SecreteoPalette.card.dark, SecreteoPalette.text.dark),
        ("primary on paper", SecreteoPalette.onAccent.light, SecreteoPalette.accent.light,
         SecreteoPalette.onAccent.light),
        ("primary on dark paper", SecreteoPalette.onAccent.dark, SecreteoPalette.accent.dark,
         SecreteoPalette.onAccent.dark),
        ("tab on the bar", SecreteoPalette.secondaryText.light, SecreteoPalette.bar.light,
         SecreteoPalette.text.light),
        ("tab on the dark bar", SecreteoPalette.secondaryText.dark, SecreteoPalette.bar.dark,
         SecreteoPalette.text.dark),
        ("segment on its well", SecreteoPalette.secondaryText.light, SecreteoPalette.control.light,
         SecreteoPalette.text.light),
        ("segment on its dark well", SecreteoPalette.secondaryText.dark, SecreteoPalette.control.dark,
         SecreteoPalette.text.dark),
        ("primary on lacquer", SecreteoPalette.capsulePrimaryText.light, SecreteoPalette.capsulePrimaryBottom.light,
         SecreteoPalette.capsuleInk.light),
        ("quiet on lacquer", SecreteoPalette.capsuleSecondaryText.light, SecreteoPalette.lacquer.light, 0xFFFFFF),
        ("capsule text on lacquer", SecreteoPalette.capsuleText.light, SecreteoPalette.lacquer.light, 0xFFFFFF)
    ])
    func textStaysReadableUnderThePointer(_ spec: (String, UInt32, UInt32, UInt32)) {
        let (name, ink, surface, wash) = spec
        let washedInk = Self.blend(wash, over: ink, alpha: Feedback.hoverWash)
        let washedSurface = Self.blend(wash, over: surface, alpha: Feedback.hoverWash)
        #expect(Self.contrast(washedInk, washedSurface) >= 4.5, "\(name)")
    }

    private static func blend(_ foreground: UInt32, over background: UInt32, alpha: Double) -> UInt32 {
        func mix(_ shift: UInt32) -> UInt32 {
            let front = Double((foreground >> shift) & 0xFF), back = Double((background >> shift) & 0xFF)
            return UInt32((front * alpha + back * (1 - alpha)).rounded()) << shift
        }
        return mix(16) | mix(8) | mix(0)
    }

    private static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let lighter = max(luminance(first), luminance(second)), darker = min(luminance(first), luminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((hex >> shift) & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
