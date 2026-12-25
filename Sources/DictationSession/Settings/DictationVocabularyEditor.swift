import DictationKit
import SwiftUI

/// Names and terms that guide recognition and post-ASR vocabulary normalization.
struct DictationVocabularyEditor: View {
    @Binding var stored: String
    @State private var newTerm = ""

    private var terms: [String] {
        var seen = Set<String>()
        return DictationVocabularyNormalizer.parse(stored).filter { seen.insert($0.lowercased()).inserted }
    }

    var body: some View {
        Group {
            ForEach(terms, id: \.self) { term in
                HStack {
                    Text(term)
                    Spacer()
                    Button {
                        stored = terms.filter { $0 != term }.joined(separator: ", ")
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(SecreteoDesign.secondaryText)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.secreteoPress(radius: 6))
                    .settingsFocusRing(radius: 6)
                    .accessibilityLabel(L10n.format("Remove “%@”", term))
                    .accessibilityIdentifier("settings-dictation-vocabulary-remove")
                    .help(L10n.format("Remove “%@”", term))
                }
            }
            HStack {
                TextField("Add Term", text: $newTerm)
                    .onSubmit(add)
                    .accessibilityLabel(L10n.text("Add Term"))
                    .accessibilityIdentifier("settings-dictation-vocabulary-field")
                let fits = Self.canAdd(newTerm, to: stored)
                if !fits || terms.count >= DictationDictionaryBackup.maximumVocabularyTerms {
                    DictionaryLimitLabel(
                        count: terms.count, limit: DictationDictionaryBackup.maximumVocabularyTerms,
                        identifier: "settings-dictation-vocabulary-limit")
                }
                Button("Add", action: add)
                    .disabled(DictationVocabularyNormalizer.parse(newTerm).isEmpty || !fits)
                    .accessibilityIdentifier("settings-dictation-vocabulary-add")
            }
        }
    }

    private func add() {
        guard Self.canAdd(newTerm, to: stored) else { return }
        let updated = Self.merging(newTerm, into: stored)
        if updated != stored { stored = updated }
        newTerm = ""
    }

    /// Recognition reads only the first terms up to the limit, so more would be silently ignored.
    static func canAdd(_ input: String, to stored: String) -> Bool {
        let current = DictationVocabularyNormalizer.parse(merging("", into: stored)).count
        let updated = DictationVocabularyNormalizer.parse(merging(input, into: stored)).count
        return updated <= max(DictationDictionaryBackup.maximumVocabularyTerms, current)
    }

    /// Parses comma/newline-separated terms, updating casing of existing entries in place.
    static func merging(_ input: String, into stored: String) -> String {
        var result: [String] = []
        var indexByFolded: [String: Int] = [:]
        for term in DictationVocabularyNormalizer.parse(stored) {
            let key = term.lowercased()
            if indexByFolded[key] == nil {
                indexByFolded[key] = result.count
                result.append(term)
            }
        }
        for candidate in DictationVocabularyNormalizer.parse(input) {
            let key = candidate.lowercased()
            if let existingIndex = indexByFolded[key] {
                result[existingIndex] = candidate
            } else {
                indexByFolded[key] = result.count
                result.append(candidate)
            }
        }
        return result.joined(separator: ", ")
    }
}

/// How full a capped list is, shown once it is or when what is typed would not fit.
struct DictionaryLimitLabel: View {
    let count: Int
    let limit: Int
    let identifier: String

    var body: some View {
        Text(L10n.format("%d of %d", count, limit))
            .font(.secreteo(.micro))
            .monospacedDigit()
            .foregroundStyle(count >= limit ? SecreteoDesign.notSent : SecreteoDesign.secondaryText)
            .accessibilityIdentifier(identifier)
    }
}
