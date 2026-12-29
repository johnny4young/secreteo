import Foundation

/// Spoken file and symbol mentions for Code / Terminal profiles: "arroba Sources slash Foo punto swift" and
/// "at Foo dot swift" become "@Sources/Foo.swift" and "@Foo.swift".
enum DictationCodeMentions {
    private static let extensions = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "go", "rs", "md", "json", "yml", "yaml", "toml", "sh",
        "zsh", "css", "scss", "html", "xml", "sql", "rb", "kt", "java", "c", "h", "cpp", "hpp", "m", "mm", "plist",
        "xcstrings", "txt", "csv", "lock", "tf", "proto", "graphql", "vue", "svelte", "php", "lua", "zig", "dart"
    ]
    private static let dotfiles = ["env", "github", "gitignore", "vscode", "claude", "zshrc", "nvmrc", "npmrc"]
    /// Where an English path without a file has to start; "at home slash work" is prose.
    private static let sourceFolders: Set<String> = [
        "src", "lib", "sources", "tests", "docs", "scripts", "packages", "components", "utils"
    ]
    /// Before "arroba", these name the sign itself.
    private static let signWords: Set<String> = [
        "el", "la", "los", "las", "un", "una", "este", "esta", "s\u{ED}mbolo", "signo", "tecla", "palabra"
    ]

    private static let slash = #"(?:[ \t]+(?:slash|barra|diagonal)[ \t]+|/)"#
    private static let dot = #"(?:[ \t]+(?:punto|dot)[ \t]+|\.)"#
    private static let expression: NSRegularExpression? = {
        let name = #"(?!(?:slash|barra|diagonal|punto|dot)(?![\p{L}\p{N}_]))[\p{L}\p{N}_][\p{L}\p{N}_+-]*+"#
        let leadingDot = #"(?:(?:punto|dot)[ \t]+|\.)"#
        let part = "(?:\(slash)\(leadingDot)?|\(dot))\(name)"
        let end = "(?!(?:\(slash)|\(dot))[\\p{L}\\p{N}_])"
        let file = "\(leadingDot)?\(name)(?:\(part)){0,12}\(dot)(?:\(extensions.joined(separator: "|")))"
            + "(?![\\p{L}\\p{N}_+-])\(end)"
        let dotfile = "\(leadingDot)(?:\(dotfiles.joined(separator: "|")))(?![\\p{L}\\p{N}_+-])(?:\\.\(name))?\(end)"
        let path = "\(name)(?:\(slash)\(leadingDot)?\(name)){1,12}\(end)"
        let pattern = #"(?<![\p{L}\p{N}@])(?<sign>arroba|at)[ \t]+"#
            + "(?:(?<file>\(file)|\(dotfile))|(?<path>\(path))|(?<symbol>\(name)\(end)))"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    static func applying(
        to rawText: String, lexicon: DictationLexicon, excluding: (String) -> [Range<String.Index>] = { _ in [] }
    ) -> String {
        guard rawText.utf8.count <= DictationSpokenQuantities.maximumBytes else { return rawText }
        let text = rawText.precomposedStringWithCanonicalMapping
        let edits = edits(in: text, lexicon: lexicon)
        guard !edits.isEmpty else { return rawText }
        let excluded = excluding(text) + DictationSpokenQuantities.codeSpans(in: text)
        return DictationSpokenQuantities.replacing(edits, in: text, excluding: excluded) ?? rawText
    }

    /// Edits in document order; `text` must be precomposed.
    static func edits(in text: String, lexicon: DictationLexicon) -> [DictationSpokenQuantities.Edit] {
        guard let expression else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            func group(_ name: String) -> String? {
                Range(match.range(withName: name), in: text).map { String(text[$0]) }
            }
            guard let range = Range(match.range, in: text), let sign = group("sign"),
                  let spoken = group("file") ?? group("path") ?? group("symbol") else { return nil }
            let mention = joined(spoken, isFile: group("file") != nil)
            let isMention = sign.lowercased() == "arroba"
                ? isSpanishMention(mention, isSymbol: group("symbol") != nil, at: range.lowerBound, in: text, lexicon)
                : isEnglishMention(mention, isFile: group("file") != nil)
            return isMention && !isAddress(mention) ? (range, "@" + mention) : nil
        }
    }

    private static func joined(_ spoken: String, isFile: Bool) -> String {
        var name = spoken
        for (pattern, mark) in [(slash, "/"), (dot, "."), (#"^(?:punto|dot)[ \t]+"#, "."),
                                (#"/(?:punto|dot)[ \t]+"#, "/.")] {
            name = name.replacingOccurrences(of: pattern, with: mark, options: [.regularExpression, .caseInsensitive])
        }
        // A recognizer may write "punto Swift".
        guard isFile, let last = name.lastIndex(of: ".") else { return name }
        return name[..<last] + name[last...].lowercased()
    }

    /// "Arroba" names a mention unless it is the sign itself or an ordinary word follows: "arroba para empezar".
    private static func isSpanishMention(
        _ mention: String, isSymbol: Bool, at start: String.Index, in text: String, _ lexicon: DictationLexicon
    ) -> Bool {
        if let word = DictationCleanCommands.previousWord(before: start, in: text), signWords.contains(word) {
            return false
        }
        guard mention.contains(where: \.isLetter) else { return false }
        return !isSymbol || !mention.allSatisfy(\.isLetter) || !(lexicon.contains(mention.lowercased(), true) ?? true)
    }

    /// "At" is an everyday word, so only a file or a path in a source folder makes it a mention.
    private static func isEnglishMention(_ mention: String, isFile: Bool) -> Bool {
        let name = mention.lowercased()
        guard isFile else { return sourceFolders.contains(name.prefix { $0 != "/" }.description) && name.contains("/") }
        // "Next.js" is a framework and "p.m" a time.
        let stem = name.split(separator: ".").first ?? ""
        return !DictationScreenVocabulary.jsFrameworks.contains(name)
            && (mention.hasPrefix(".") || (stem.count > 1 && stem.contains(where: \.isLetter)))
    }

    /// "Empresa.com.py" is an address too, but "tsconfig.app.json" is a file.
    private static func isAddress(_ mention: String) -> Bool {
        mention.lowercased().split(separator: "/").contains { part in
            let labels = part.split(separator: ".").dropFirst().map(String.init)
            return labels.last.map(DictationSpokenDomains.topLevelDomains.contains) == true
                || !Set(["com", "org", "net", "edu", "gov"]).isDisjoint(with: labels)
        }
    }
}
