import DictationKit
import Foundation

/// One dictation that speaks a list, as Clean writes it with and without list formatting.
/// The app that receives a paste decides, since a line break can run a command in a terminal.
struct DictationListForms: Equatable {
    var formatted: String
    var plain: String

    /// What to paste for `text`, one of these forms or a rewrite of the formatted one.
    func pasting(_ text: String, intoAppWith bundleIdentifier: String?) -> String {
        if DictationProfilePreset.isTerminal(bundleIdentifier: bundleIdentifier) {
            return text.contains(where: \.isNewline) ? plain : text
        }
        return text == plain ? formatted : text
    }

    /// Both forms after a spoken correction, or the forms as they were when it means something else in each.
    func corrected(by command: DictationCorrectionCommand) -> Self {
        func edited(_ text: String) -> String? {
            command.edit(in: text).map { (text as NSString).replacingCharacters(in: $0.range, with: $0.replacement) }
        }
        guard let formatted = edited(formatted), let plain = edited(plain),
              DictationCleanLists.applying(to: plain).compare(formatted, options: .caseInsensitive) == .orderedSame
        else { return self }
        return Self(formatted: formatted, plain: plain)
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
