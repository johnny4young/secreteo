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
        ("capsule text on lacquer", SecreteoPalette.capsuleText.light, SecreteoPalette.lacquer.light, 0xFFFFFF),
        ("delete on paper", SecreteoPalette.notSent.light, SecreteoPalette.window.light,
         SecreteoPalette.text.light),
        ("delete on dark paper", SecreteoPalette.notSent.dark, SecreteoPalette.window.dark,
         SecreteoPalette.text.dark),
        ("tertiary on paper", SecreteoPalette.tertiaryText.light, SecreteoPalette.window.light,
         SecreteoPalette.text.light),
        ("tertiary on dark paper", SecreteoPalette.tertiaryText.dark, SecreteoPalette.window.dark,
         SecreteoPalette.text.dark),
        ("link on a card", SecreteoPalette.accent.light, SecreteoPalette.card.light, nil),
        ("link on a dark card", SecreteoPalette.accent.dark, SecreteoPalette.card.dark, nil)
    ] as [(String, UInt32, UInt32, UInt32?)])
    func textStaysReadableUnderThePointer(_ spec: (String, UInt32, UInt32, UInt32?)) {
        let (name, ink, surface, wash) = spec
        let opacity = Feedback.opacity(isEnabled: true, isPressed: false, isHovered: true, dimsOnHover: wash == nil)
        let tint = wash ?? surface
        let shownInk = SecreteoDesignTests.blend(
            SecreteoDesignTests.blend(tint, over: ink, alpha: wash == nil ? 0 : Feedback.hoverWash),
            over: surface, alpha: opacity)
        let shownSurface = SecreteoDesignTests.blend(tint, over: surface, alpha: Feedback.hoverWash)
        #expect(SecreteoDesignTests.contrast(shownInk, shownSurface) >= 4.5, "\(name)")
    }
}
