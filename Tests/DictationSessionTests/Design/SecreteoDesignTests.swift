import AppKit
import Foundation
import SwiftUI
import Testing

@testable import DictationSession

struct SecreteoDesignTests {
    private static let repository = DictationModelFixture.root

    @Test
    func amberMatchesPortavozExactly() {
        #expect(SecreteoPalette.amber == SecreteoColor(light: 0xE9A318, dark: 0xF4B63C))
    }

    @Test(arguments: [
        ("text on paper", SecreteoPalette.text.light, SecreteoPalette.window.light),
        ("secondary on paper", SecreteoPalette.secondaryText.light, SecreteoPalette.window.light),
        ("tertiary on paper", SecreteoPalette.tertiaryText.light, SecreteoPalette.window.light),
        ("accent on paper", SecreteoPalette.accent.light, SecreteoPalette.window.light),
        ("verified on paper", SecreteoPalette.verified.light, SecreteoPalette.window.light),
        ("not sent on paper", SecreteoPalette.notSent.light, SecreteoPalette.window.light),
        ("text on dark", SecreteoPalette.text.dark, SecreteoPalette.window.dark),
        ("secondary on dark", SecreteoPalette.secondaryText.dark, SecreteoPalette.window.dark),
        ("tertiary on dark", SecreteoPalette.tertiaryText.dark, SecreteoPalette.window.dark),
        ("accent on dark", SecreteoPalette.accent.dark, SecreteoPalette.window.dark),
        ("verified on dark", SecreteoPalette.verified.dark, SecreteoPalette.window.dark),
        ("not sent on dark", SecreteoPalette.notSent.dark, SecreteoPalette.window.dark),
        ("capsule text", SecreteoPalette.capsuleText.light, SecreteoPalette.lacquer.light),
        ("capsule secondary", SecreteoPalette.capsuleSecondaryText.light, SecreteoPalette.lacquer.light),
        ("capsule tertiary", SecreteoPalette.capsuleTertiaryText.light, SecreteoPalette.lacquer.light),
        ("primary button top", SecreteoPalette.capsulePrimaryText.light, SecreteoPalette.capsulePrimaryTop.light),
        ("primary button bottom", SecreteoPalette.capsulePrimaryText.light, SecreteoPalette.capsulePrimaryBottom.light),
        ("capsule accent", SecreteoPalette.capsuleAccent.light, SecreteoPalette.lacquer.light),
        ("capsule verified", SecreteoPalette.capsuleVerified.light, SecreteoPalette.lacquer.light),
        ("capsule not sent", SecreteoPalette.capsuleNotSent.light, SecreteoPalette.lacquer.light),
        ("amber on capsule", SecreteoPalette.amber.dark, SecreteoPalette.lacquer.light),
        ("white on accent", 0xFFFFFF, SecreteoPalette.accent.light),
        ("text on card", SecreteoPalette.text.light, SecreteoPalette.card.light),
        ("secondary on card", SecreteoPalette.secondaryText.light, SecreteoPalette.card.light),
        ("tertiary on card", SecreteoPalette.tertiaryText.light, SecreteoPalette.card.light),
        ("accent on card", SecreteoPalette.accent.light, SecreteoPalette.card.light),
        ("not sent on card", SecreteoPalette.notSent.light, SecreteoPalette.card.light),
        ("verified on card", SecreteoPalette.verified.light, SecreteoPalette.card.light),
        ("text on dark card", SecreteoPalette.text.dark, SecreteoPalette.card.dark),
        ("secondary on dark card", SecreteoPalette.secondaryText.dark, SecreteoPalette.card.dark),
        ("tertiary on dark card", SecreteoPalette.tertiaryText.dark, SecreteoPalette.card.dark),
        ("accent on dark card", SecreteoPalette.accent.dark, SecreteoPalette.card.dark),
        ("not sent on dark card", SecreteoPalette.notSent.dark, SecreteoPalette.card.dark),
        ("verified on dark card", SecreteoPalette.verified.dark, SecreteoPalette.card.dark),
        ("secondary on bar", SecreteoPalette.secondaryText.light, SecreteoPalette.bar.light),
        ("accent on bar", SecreteoPalette.accent.light, SecreteoPalette.bar.light),
        ("secondary on dark bar", SecreteoPalette.secondaryText.dark, SecreteoPalette.bar.dark),
        ("accent on dark bar", SecreteoPalette.accent.dark, SecreteoPalette.bar.dark),
        ("secondary on control", SecreteoPalette.secondaryText.light, SecreteoPalette.control.light),
        ("tertiary on control", SecreteoPalette.tertiaryText.light, SecreteoPalette.control.light),
        ("secondary on dark control", SecreteoPalette.secondaryText.dark, SecreteoPalette.control.dark),
        ("tertiary on dark control", SecreteoPalette.tertiaryText.dark, SecreteoPalette.control.dark),
        ("segment text", SecreteoPalette.segmentText.light, SecreteoPalette.segment.light),
        ("dark segment text", SecreteoPalette.segmentText.dark, SecreteoPalette.segment.dark),
        ("text on amber", SecreteoPalette.onAmber.light, SecreteoPalette.amber.light),
        ("text on dark amber", SecreteoPalette.onAmber.dark, SecreteoPalette.amber.dark),
        ("row text on accent", SecreteoPalette.onAccent.light, SecreteoPalette.accent.light),
        ("row text on dark accent", SecreteoPalette.onAccent.dark, SecreteoPalette.accent.dark),
        ("capsule text on its highlight", SecreteoPalette.capsuleText.light, SecreteoPalette.capsuleHighlight.light),
        ("capsule secondary on its highlight", SecreteoPalette.capsuleSecondaryText.light,
         SecreteoPalette.capsuleHighlight.light),
        ("ink on an amber key", SecreteoPalette.capsuleInk.light, SecreteoPalette.capsuleAmber.light),
        ("ink on a paper button", SecreteoPalette.capsuleInk.light, SecreteoPalette.capsuleAccent.light),
        ("white on the system tint", 0xFFFFFF, SecreteoPalette.tint.light),
        ("white on the dark system tint", 0xFFFFFF, SecreteoPalette.tint.dark),
        ("text on a card", SecreteoPalette.text.light, SecreteoPalette.card.light),
        ("secondary on a card", SecreteoPalette.secondaryText.light, SecreteoPalette.card.light),
        ("tertiary on a card", SecreteoPalette.tertiaryText.light, SecreteoPalette.card.light),
        ("accent on a card", SecreteoPalette.accent.light, SecreteoPalette.card.light),
        ("text on a dark card", SecreteoPalette.text.dark, SecreteoPalette.card.dark),
        ("secondary on a dark card", SecreteoPalette.secondaryText.dark, SecreteoPalette.card.dark),
        ("tertiary on a dark card", SecreteoPalette.tertiaryText.dark, SecreteoPalette.card.dark),
        ("accent on a dark card", SecreteoPalette.accent.dark, SecreteoPalette.card.dark),
        ("text on card, light", SecreteoPalette.text.light, SecreteoPalette.card.light),
        ("text on card, dark", SecreteoPalette.text.dark, SecreteoPalette.card.dark),
        ("text on field, light", SecreteoPalette.text.light, SecreteoPalette.field.light),
        ("text on field, dark", SecreteoPalette.text.dark, SecreteoPalette.field.dark),
        ("secondary on card, light", SecreteoPalette.secondaryText.light, SecreteoPalette.card.light),
        ("secondary on card, dark", SecreteoPalette.secondaryText.dark, SecreteoPalette.card.dark),
        ("secondary on field, light", SecreteoPalette.secondaryText.light, SecreteoPalette.field.light),
        ("secondary on field, dark", SecreteoPalette.secondaryText.dark, SecreteoPalette.field.dark),
        ("tertiary on card, light", SecreteoPalette.tertiaryText.light, SecreteoPalette.card.light),
        ("tertiary on card, dark", SecreteoPalette.tertiaryText.dark, SecreteoPalette.card.dark),
        ("tertiary on field, light", SecreteoPalette.tertiaryText.light, SecreteoPalette.field.light),
        ("tertiary on field, dark", SecreteoPalette.tertiaryText.dark, SecreteoPalette.field.dark),
        ("accent on card, light", SecreteoPalette.accent.light, SecreteoPalette.card.light),
        ("accent on card, dark", SecreteoPalette.accent.dark, SecreteoPalette.card.dark),
        ("not sent on card, light", SecreteoPalette.notSent.light, SecreteoPalette.card.light),
        ("not sent on card, dark", SecreteoPalette.notSent.dark, SecreteoPalette.card.dark),
        ("white on accent", 0xFFFFFF, SecreteoPalette.accent.light),
        ("verified on a card", SecreteoPalette.verified.light, SecreteoPalette.card.light),
        ("verified on a dark card", SecreteoPalette.verified.dark, SecreteoPalette.card.dark),
        ("ink on a light amber key", SecreteoPalette.capsuleInk.light, SecreteoPalette.amber.light),
        ("indicator stroke on its outline", SecreteoPalette.capsuleText.light, SecreteoPalette.asideOutline.light),
        ("indicator amber on its outline", SecreteoPalette.capsuleAmber.light, SecreteoPalette.asideOutline.light),
        ("indicator verified on its outline", SecreteoPalette.capsuleVerified.light, SecreteoPalette.asideOutline.light),
        ("indicator not sent on its outline", SecreteoPalette.capsuleNotSent.light, SecreteoPalette.asideOutline.light),
        ("indicator no speech on its outline", SecreteoPalette.asideQuiet.light, SecreteoPalette.asideOutline.light),
        // Lacquer under the amber wash of a quoted selection (22 %) and of a selected chip (16 %).
        ("capsule text on a quoted selection", SecreteoPalette.capsuleText.light, 0x413116),
        ("crest on a selected chip", SecreteoPalette.capsuleVoiceCrest.light, 0x332713),
        ("white on accent", 0xFFFFFF, SecreteoPalette.accent.light)
    ] as [(String, UInt32, UInt32)])
    func textMeetsContrast(_ pair: (String, UInt32, UInt32)) {
        #expect(Self.contrast(pair.1, pair.2) >= 4.5, "\(pair.0)")
    }

    @Test(arguments: [
        ("bar, light", SecreteoPalette.dayBar.light, SecreteoPalette.card.light),
        ("bar, dark", SecreteoPalette.dayBar.dark, SecreteoPalette.card.dark),
        ("empty bar, light", SecreteoPalette.emptyBar.light, SecreteoPalette.card.light),
        ("empty bar, dark", SecreteoPalette.emptyBar.dark, SecreteoPalette.card.dark),
        ("amber mark, light", SecreteoPalette.amberMark.light, SecreteoPalette.card.light),
        ("amber mark, dark", SecreteoPalette.amberMark.dark, SecreteoPalette.card.dark),
        ("current step, light", SecreteoPalette.progressEdge.light, SecreteoPalette.window.light),
        ("current step, dark", SecreteoPalette.progressEdge.dark, SecreteoPalette.window.dark),
        ("step ahead, light", SecreteoPalette.tertiaryText.light, SecreteoPalette.window.light),
        ("step ahead, dark", SecreteoPalette.tertiaryText.dark, SecreteoPalette.window.dark),
        ("step done, light", SecreteoPalette.accent.light, SecreteoPalette.window.light),
        ("step done, dark", SecreteoPalette.accent.dark, SecreteoPalette.window.dark),
        ("switch on a card, light", SecreteoPalette.tint.light, SecreteoPalette.card.light),
        ("switch on a card, dark", SecreteoPalette.tint.dark, SecreteoPalette.card.dark),
        ("caret on practice field, light", SecreteoPalette.amberMark.light, SecreteoPalette.card.light)
    ] as [(String, UInt32, UInt32)])
    func chartMarksMeetGraphicContrast(_ pair: (String, UInt32, UInt32)) {
        #expect(Self.contrast(pair.1, pair.2) >= 3, "\(pair.0)")
    }

    @Test
    func shareRampStopsMeetGraphicContrastOnCards() {
        for (index, stop) in SecreteoPalette.shareRamp.enumerated() {
            #expect(Self.contrast(stop.light, SecreteoPalette.card.light) >= 3, "shareRamp[\(index)] light")
            #expect(Self.contrast(stop.dark, SecreteoPalette.card.dark) >= 3, "shareRamp[\(index)] dark")
            #expect(
                Self.contrast(stop.highContrastLight, SecreteoPalette.card.highContrastLight) >= 4.2,
                "shareRamp[\(index)] high-contrast light")
            #expect(
                Self.contrast(stop.highContrastDark, SecreteoPalette.card.highContrastDark) >= 4.2,
                "shareRamp[\(index)] high-contrast dark")
        }
    }

    @Test(arguments: [
        ("hc text on paper", SecreteoPalette.text.highContrastLight, SecreteoPalette.window.highContrastLight),
        ("hc secondary on paper", SecreteoPalette.secondaryText.highContrastLight, SecreteoPalette.window.highContrastLight),
        ("hc tertiary on paper", SecreteoPalette.tertiaryText.highContrastLight, SecreteoPalette.window.highContrastLight),
        ("hc accent on paper", SecreteoPalette.accent.highContrastLight, SecreteoPalette.window.highContrastLight),
        ("hc verified on paper", SecreteoPalette.verified.highContrastLight, SecreteoPalette.window.highContrastLight),
        ("hc not sent on paper", SecreteoPalette.notSent.highContrastLight, SecreteoPalette.window.highContrastLight),
        ("hc text on card", SecreteoPalette.text.highContrastLight, SecreteoPalette.card.highContrastLight),
        ("hc secondary on card", SecreteoPalette.secondaryText.highContrastLight, SecreteoPalette.card.highContrastLight),
        ("hc tertiary on card", SecreteoPalette.tertiaryText.highContrastLight, SecreteoPalette.card.highContrastLight),
        ("hc verified on card", SecreteoPalette.verified.highContrastLight, SecreteoPalette.card.highContrastLight),
        ("hc not sent on card", SecreteoPalette.notSent.highContrastLight, SecreteoPalette.card.highContrastLight),
        ("hc secondary on field", SecreteoPalette.secondaryText.highContrastLight, SecreteoPalette.field.highContrastLight),
        ("hc tertiary on field", SecreteoPalette.tertiaryText.highContrastLight, SecreteoPalette.field.highContrastLight),
        ("hc secondary on bar", SecreteoPalette.secondaryText.highContrastLight, SecreteoPalette.bar.highContrastLight),
        ("hc accent on bar", SecreteoPalette.accent.highContrastLight, SecreteoPalette.bar.highContrastLight),
        ("hc text on dark", SecreteoPalette.text.highContrastDark, SecreteoPalette.window.highContrastDark),
        ("hc secondary on dark", SecreteoPalette.secondaryText.highContrastDark, SecreteoPalette.window.highContrastDark),
        ("hc tertiary on dark", SecreteoPalette.tertiaryText.highContrastDark, SecreteoPalette.window.highContrastDark),
        ("hc verified on dark card", SecreteoPalette.verified.highContrastDark, SecreteoPalette.card.highContrastDark),
        ("hc not sent on dark card", SecreteoPalette.notSent.highContrastDark, SecreteoPalette.card.highContrastDark)
    ] as [(String, UInt32, UInt32)])
    func increasedContrastTextMeetsHighContrast(_ pair: (String, UInt32, UInt32)) {
        #expect(Self.contrast(pair.1, pair.2) >= 7.0, "\(pair.0)")
    }

    @Test(arguments: [
        ("hc hairline on card, light", SecreteoPalette.text.highContrastLight, 0.48, SecreteoPalette.card.highContrastLight),
        ("hc hairline on window, light", SecreteoPalette.text.highContrastLight, 0.48, SecreteoPalette.window.highContrastLight),
        ("hc controlBorder on card, light", SecreteoPalette.text.highContrastLight, 0.55, SecreteoPalette.card.highContrastLight),
        ("hc controlBorder on window, light", SecreteoPalette.text.highContrastLight, 0.55, SecreteoPalette.window.highContrastLight),
        ("hc keyEdge on keyCap, light", SecreteoPalette.text.highContrastLight, 0.65, SecreteoPalette.keyCap.highContrastLight),
        ("hc selectedBorder on bar, light", SecreteoPalette.accent.highContrastLight, 0.85, SecreteoPalette.bar.highContrastLight),
        ("hc selectedBorder on control, light", SecreteoPalette.accent.highContrastLight, 0.85, SecreteoPalette.control.highContrastLight),
        ("hc notSentBorder on card, light", SecreteoPalette.notSent.highContrastLight, 0.9, SecreteoPalette.card.highContrastLight),
        ("hc hairline on card, dark", SecreteoPalette.text.highContrastDark, 0.48, SecreteoPalette.card.highContrastDark),
        ("hc selectedBorder on bar, dark", SecreteoPalette.accent.highContrastDark, 0.85, SecreteoPalette.bar.highContrastDark)
    ] as [(String, UInt32, Double, UInt32)])
    func increasedContrastBordersMeetComponentContrast(_ spec: (String, UInt32, Double, UInt32)) {
        let blended = Self.blend(spec.1, over: spec.3, alpha: spec.2)
        #expect(Self.contrast(blended, spec.3) >= 3.0, "\(spec.0)")
    }

    @Test
    func diffWashTokensMeetTextContrastAcrossSurfaces() {
        let surfaces: [(String, SecreteoColor)] = [("window", SecreteoPalette.window), ("card", SecreteoPalette.card)]
        for (surfaceName, surface) in surfaces {
            let lightAdded = Self.blend(SecreteoPalette.verified.light, over: surface.light, alpha: 0.14)
            let darkAdded = Self.blend(SecreteoPalette.verified.dark, over: surface.dark, alpha: 0.14)
            let hcLightAdded = Self.blend(
                SecreteoPalette.verified.highContrastLight, over: surface.highContrastLight, alpha: 0.20)
            let hcDarkAdded = Self.blend(
                SecreteoPalette.verified.highContrastDark, over: surface.highContrastDark, alpha: 0.20)
            #expect(Self.contrast(SecreteoPalette.text.light, lightAdded) >= 4.5, "added light on \(surfaceName)")
            #expect(Self.contrast(SecreteoPalette.text.dark, darkAdded) >= 4.5, "added dark on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.text.highContrastLight, hcLightAdded) >= 7.0,
                "added hc light on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.text.highContrastDark, hcDarkAdded) >= 7.0,
                "added hc dark on \(surfaceName)")

            let lightRemoved = Self.blend(SecreteoPalette.notSent.light, over: surface.light, alpha: 0.12)
            let darkRemoved = Self.blend(SecreteoPalette.notSent.dark, over: surface.dark, alpha: 0.12)
            let hcLightRemoved = Self.blend(
                SecreteoPalette.notSent.highContrastLight, over: surface.highContrastLight, alpha: 0.18)
            let hcDarkRemoved = Self.blend(
                SecreteoPalette.notSent.highContrastDark, over: surface.highContrastDark, alpha: 0.18)
            #expect(Self.contrast(SecreteoPalette.text.light, lightRemoved) >= 4.5, "replaced light on \(surfaceName)")
            #expect(Self.contrast(SecreteoPalette.text.dark, darkRemoved) >= 4.5, "replaced dark on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.text.highContrastLight, hcLightRemoved) >= 7.0,
                "replaced hc light on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.text.highContrastDark, hcDarkRemoved) >= 7.0,
                "replaced hc dark on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.secondaryText.light, lightRemoved) >= 4.5,
                "removed light on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.secondaryText.dark, darkRemoved) >= 4.5,
                "removed dark on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.secondaryText.highContrastLight, hcLightRemoved) >= 7.0,
                "removed hc light on \(surfaceName)")
            #expect(
                Self.contrast(SecreteoPalette.secondaryText.highContrastDark, hcDarkRemoved) >= 7.0,
                "removed hc dark on \(surfaceName)")
        }

        // Verify the design tokens themselves exist and resolve distinct washes.
        #expect(SecreteoDesign.diffAddedWash != SecreteoDesign.diffRemovedWash)
    }

    @Test
    func bordersThickenUnderIncreasedContrast() {
        #expect(SecreteoDesign.borderWidth(.standard) == 1)
        #expect(SecreteoDesign.borderWidth(.increased) == 1.5)
    }

    @Test
    func dynamicColorsFollowTheAppearance() throws {
        let accent = SecreteoPalette.accent.nsColor(alpha: 1) { false }
        let hcAccent = SecreteoPalette.accent.nsColor(alpha: 1) { true }
        let secondary = SecreteoPalette.secondaryText.nsColor(alpha: 1) { false }
        let hcSecondary = SecreteoPalette.secondaryText.nsColor(alpha: 1) { true }
        let hairline = SecreteoPalette.text.nsColor(alpha: 0.14, highContrastAlpha: 0.48) { false }
        let hcHairline = SecreteoPalette.text.nsColor(alpha: 0.14, highContrastAlpha: 0.48) { true }
        let resolved = { (appearance: NSAppearance.Name, color: NSColor) -> NSColor? in
            var result: NSColor?
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                result = color.usingColorSpace(.sRGB)
            }
            return result
        }

        let lightAccent = try #require(resolved(.aqua, accent))
        let darkAccent = try #require(resolved(.darkAqua, accent))
        let hcLightAccent = try #require(resolved(.aqua, hcAccent))
        let hcDarkAccent = try #require(resolved(.darkAqua, hcAccent))
        #expect(Int((lightAccent.redComponent * 255).rounded()) == 0x1A)
        #expect(Int((darkAccent.redComponent * 255).rounded()) == 0xF7)
        #expect(Int((hcLightAccent.redComponent * 255).rounded()) == 0x00)
        #expect(Int((hcDarkAccent.redComponent * 255).rounded()) == 0xFF)

        let lightSecondary = try #require(resolved(.aqua, secondary))
        let hcLightSecondary = try #require(resolved(.aqua, hcSecondary))
        #expect(Int((lightSecondary.redComponent * 255).rounded()) == 0x58)
        #expect(Int((hcLightSecondary.redComponent * 255).rounded()) == 0x36)

        let lightHairline = try #require(resolved(.aqua, hairline))
        let hcLightHairline = try #require(resolved(.aqua, hcHairline))
        #expect(abs(lightHairline.alphaComponent - 0.14) < 0.01)
        #expect(abs(hcLightHairline.alphaComponent - 0.48) < 0.01)
    }

    @Test
    func theSerifFontShipsInTheFolderTheAppRegisters() throws {
        let plist = try String(contentsOf: Self.repository.appending(path: "Apps/Secreteo/Info.plist"), encoding: .utf8)
        #expect(plist.contains("<key>ATSApplicationFontsPath</key>\n\t<string>Fonts</string>"))
        let fonts = Self.repository.appending(path: "Apps/Secreteo/Resources/Fonts")
        for name in [SecreteoSerif.regularName, SecreteoSerif.italicName] {
            let url = fonts.appending(path: "\(name).ttf")
            let descriptors = try #require(CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])
            let postScript = descriptors.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
            #expect(postScript == [name])
        }
        let notices = try String(contentsOf: Self.repository.appending(path: "THIRD-PARTY-NOTICES.md"), encoding: .utf8)
        #expect(notices.contains("## Instrument Serif"))
        #expect(notices.contains("SIL OPEN FONT LICENSE Version 1.1"))
    }

    static func blend(_ foreground: UInt32, over background: UInt32, alpha: Double) -> UInt32 {
        func mix(_ shift: UInt32) -> UInt32 {
            let fg = Double((foreground >> shift) & 0xFF)
            let bg = Double((background >> shift) & 0xFF)
            return UInt32((fg * alpha + bg * (1 - alpha)).rounded()) << shift
        }
        return mix(16) | mix(8) | mix(0)
    }

    static func contrast(_ foreground: UInt32, _ background: UInt32) -> Double {
        let lighter = max(luminance(foreground), luminance(background))
        let darker = min(luminance(foreground), luminance(background))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((hex >> shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
