import DictationKit
import Foundation

/// One dictation that speaks a list, as Clean writes it with and without list formatting.
/// The app that receives a paste decides, since a line break can run a command in a terminal.
struct DictationListForms: Equatable {
    var formatted: String
    var plain: String

    /// What to paste for `text`, one of these forms or a rewrite of the formatted one. A rewrite has no spoken form,
    /// so a terminal gets its own words on one line.
    func pasting(_ text: String, intoAppWith bundleIdentifier: String?) -> String {
        guard DictationProfilePreset.isTerminal(bundleIdentifier: bundleIdentifier) else {
            return text == plain ? formatted : text
        }
        if text == formatted || text == plain { return plain }
        return text.contains(where: \.isNewline) ? DictationCleanLists.joiningLines(of: text) : text
    }

    /// The forms once a spoken correction left `text` in the field.
    static func corrected(to text: String) -> Self {
        Self(formatted: text, plain: DictationCleanLists.joiningLines(of: text))
    }
}

extension DictationTextPreferenceSnapshot {
    /// Nil when `text` speaks no list that Clean formats.
    func listForms(of text: String) -> DictationListForms? {
        guard mode.appliesCleanRules, !preservesCodeTokens else { return nil }
        var (formatting, plain) = (self, self)
        formatting.formatsLists = true
        plain.formatsLists = false
        let forms = DictationListForms(formatted: formatting.applying(to: text), plain: plain.applying(to: text))
        return forms.formatted == forms.plain ? nil : forms
    }
}

extension DictationController {
    /// Read before the session completes, while its text policy still applies.
    func sessionListForms() -> DictationListForms? {
        textPolicy.listForms(of: DictationAssembler.text(confirmed: confirmedText, partial: partialText))
    }
}
