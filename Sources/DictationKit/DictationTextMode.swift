/// A post-recognition choice. Literal and clean are deterministic; polish is the one
/// generative mode, chosen explicitly, and always starts from the clean text.
public enum DictationTextMode: String, Codable, CaseIterable, Sendable {
    case literal
    case clean
    case polish

    /// Polish runs the clean rules first, so the deterministic tier applies to both.
    public var appliesCleanRules: Bool { self != .literal }
}

/// Per-application spoken language override. Nil on a profile follows the global language.
public enum DictationLanguageChoice: String, Codable, CaseIterable, Sendable {
    case automatic = "auto"
    case english = "en"
    case spanish = "es"
}

/// How dictated text is delivered into a captured target. Nil on a profile uses `.paste`.
public enum DictationInsertMethod: String, Codable, CaseIterable, Sendable {
    case paste
    case type
}

/// Application identity and an optional browser domain; window titles, full URLs and editor contents are not stored.
public struct DictationApplicationTextProfile: Codable, Equatable, Identifiable, Sendable {
    public let bundleIdentifier: String
    /// Optional normalized hostname (such as `github.com`) for browser-scoped rules.
    public var domain: String?
    public var mode: DictationTextMode
    /// The Polish recipe for this application; nil is the conservative copy edit.
    public var polishRecipeID: String?
    /// Nil follows the default translation; `.off` keeps this application untranslated.
    public var translationTarget: DictationTranslationTarget?
    /// When true (Code / Terminal preset), preserves camelCase, snake_case, CLI flags,
    /// and skips cursor recasing so shell commands and identifiers stay verbatim.
    public var preservesCodeTokens: Bool?
    /// Nil follows the global dictation language.
    public var language: DictationLanguageChoice?
    /// Nil uses paste-and-restore; `.type` posts Unicode key events, except for text with line breaks or tabs, which is pasted.
    public var insertMethod: DictationInsertMethod?
    /// Sends Return after a verified insertion; terminals never verify, so it has no effect there.
    public var pressReturnAfterInsert: Bool?
    public var id: String { domain.map { "\(bundleIdentifier)#\($0)" } ?? bundleIdentifier }
    public var keepsCodeTokens: Bool { preservesCodeTokens == true }
    public var effectiveInsertMethod: DictationInsertMethod { insertMethod ?? .paste }
    public var pressesReturnAfterInsert: Bool {
        pressReturnAfterInsert == true && !DictationProfilePreset.isTerminal(bundleIdentifier: bundleIdentifier)
    }

    public init(
        bundleIdentifier: String, domain: String? = nil, mode: DictationTextMode, polishRecipeID: String? = nil,
        translationTarget: DictationTranslationTarget? = nil,
        preservesCodeTokens: Bool? = nil,
        language: DictationLanguageChoice? = nil,
        insertMethod: DictationInsertMethod? = nil,
        pressReturnAfterInsert: Bool? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        if var cleaned = domain?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            while cleaned.hasSuffix(".") { cleaned.removeLast() }
            self.domain = cleaned.isEmpty ? nil : cleaned
        } else {
            self.domain = nil
        }
        self.mode = mode
        self.polishRecipeID = mode == .polish ? polishRecipeID : nil
        self.translationTarget = translationTarget
        self.preservesCodeTokens = preservesCodeTokens == true ? true : nil
        self.language = language
        self.insertMethod = insertMethod == .paste ? nil : insertMethod
        self.pressReturnAfterInsert = pressReturnAfterInsert == true ? true : nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        let domain = try container.decodeIfPresent(String.self, forKey: .domain)
        let mode = try container.decode(DictationTextMode.self, forKey: .mode)
        let polishRecipeID = try container.decodeIfPresent(String.self, forKey: .polishRecipeID)
        let translationTarget = try container.decodeIfPresent(
            DictationTranslationTarget.self, forKey: .translationTarget)
        let preservesCodeTokens = try container.decodeIfPresent(Bool.self, forKey: .preservesCodeTokens)
        // Unknown values from a newer build fall back to defaults instead of dropping every profile.
        let language = try? container.decodeIfPresent(DictationLanguageChoice.self, forKey: .language)
        let insertMethod = try? container.decodeIfPresent(DictationInsertMethod.self, forKey: .insertMethod)
        let pressReturnAfterInsert = try? container.decodeIfPresent(Bool.self, forKey: .pressReturnAfterInsert)
        self.init(
            bundleIdentifier: bundleIdentifier,
            domain: domain,
            mode: mode,
            polishRecipeID: polishRecipeID,
            translationTarget: translationTarget,
            preservesCodeTokens: preservesCodeTokens,
            language: language,
            insertMethod: insertMethod,
            pressReturnAfterInsert: pressReturnAfterInsert)
    }

    public var choice: DictationTextChoice { DictationTextChoice(mode: mode, recipeID: polishRecipeID) }
}

/// Curated application profile presets so users can configure Chat, Email, and
/// Code / Terminal apps in one click without picking raw modes per app.
public enum DictationProfilePreset: String, CaseIterable, Identifiable, Sendable {
    case chat
    case email
    case code

    public var id: String { rawValue }

    public var mode: DictationTextMode {
        switch self {
        case .chat, .code: .clean
        case .email: .polish
        }
    }

    public var polishRecipeID: String? {
        switch self {
        case .chat, .code: nil
        case .email: "builtin.formal"
        }
    }

    public var preservesCodeTokens: Bool { self == .code }

    public var choice: DictationTextChoice { DictationTextChoice(mode: mode, recipeID: polishRecipeID) }

    /// Terminal emulators recognized by the Code / Terminal preset and terminal delivery policy.
    public static let terminalBundleIdentifiers: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp-Preview",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "co.zeit.hyper",
        "org.tabby",
        "com.raphaelamorim.rio",
        "dev.commandline.waveterm",
        "com.cmuxterm.app",
        "dev.herdr.app"
    ]

    public static func isTerminal(bundleIdentifier: String?) -> Bool {
        bundleIdentifier.map(terminalBundleIdentifiers.contains) ?? false
    }

    public var bundleIdentifiers: [String] {
        switch self {
        case .chat:
            [
                "com.tinyspeck.slackmacgap",
                "com.hnc.Discord",
                "com.apple.MobileSMS",
                "net.whatsapp.WhatsApp",
                "ru.keepcoder.Telegram",
                "com.microsoft.teams2"
            ]
        case .email:
            [
                "com.apple.mail",
                "com.readdle.SparkDesktop",
                "com.readdle.smartemail-Mac",
                "com.mimestream.Mimestream",
                "com.microsoft.Outlook",
                "org.mozilla.thunderbird"
            ]
        case .code:
            ["com.apple.dt.Xcode"] + Self.terminalBundleIdentifiers + [
                "com.microsoft.VSCode",
                "com.todesktop.230313mzl4w4u92",
                "dev.zed.Zed",
                "com.google.antigravity"
            ]
        }
    }

    public static func suggested(for bundleIdentifier: String) -> Self? {
        allCases.first { $0.bundleIdentifiers.contains(bundleIdentifier) }
    }

    public static func suggested(forDomain domain: String) -> Self? {
        let codeDomains = ["github.com", "gitlab.com", "bitbucket.org", "linear.app"]
        let emailDomains = ["mail.google.com", "outlook.live.com", "outlook.office.com", "fastmail.com"]
        let chatDomains = ["app.slack.com", "discord.com", "web.whatsapp.com", "teams.microsoft.com"]
        if codeDomains.contains(where: { DictationBrowserDomain.hostMatches(domain, ruleDomain: $0) }) {
            return .code
        }
        if emailDomains.contains(where: { DictationBrowserDomain.hostMatches(domain, ruleDomain: $0) }) {
            return .email
        }
        if chatDomains.contains(where: { DictationBrowserDomain.hostMatches(domain, ruleDomain: $0) }) {
            return .chat
        }
        return nil
    }

    public func makeProfile(bundleIdentifier: String, domain: String? = nil) -> DictationApplicationTextProfile {
        DictationApplicationTextProfile(
            bundleIdentifier: bundleIdentifier,
            domain: domain,
            mode: mode,
            polishRecipeID: polishRecipeID,
            preservesCodeTokens: preservesCodeTokens ? true : nil)
    }
}

/// Where dictated text is translated before it is pasted. Off and the two recognized languages only.
public enum DictationTranslationTarget: String, Codable, CaseIterable, Sendable {
    case off
    case english = "en"
    case spanish = "es"

    /// The BCP-47 language the translator produces, or nil when off.
    public var languageCode: String? { self == .off ? nil : rawValue }
}
