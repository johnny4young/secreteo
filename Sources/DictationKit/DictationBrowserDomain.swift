import Foundation

/// Normalizes and matches browser hostnames for per-domain Application Profiles
/// without storing URL paths, queries, fragments, or user credentials.
public enum DictationBrowserDomain {
    public static let orderedBrowserBundleIdentifiers: [String] = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.google.Chrome.canary",
        "company.thebrowser.Browser",
        "company.thebrowser.dia",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "net.imput.helium",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "app.zen-browser.zen",
        "org.chromium.Chromium",
        "com.vivaldi.Vivaldi",
        "com.vivaldi.Vivaldi.snapshot",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "com.operasoftware.OperaNext",
        "com.operasoftware.OperaDeveloper",
        "com.kagi.kagimacOS",
        "com.duckduckgo.macos.browser"
    ]

    public static let browserBundleIdentifiers: Set<String> = Set(orderedBrowserBundleIdentifiers)

    public static func isBrowser(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return browserBundleIdentifiers.contains(bundleIdentifier)
    }

    /// Canonicalizes user-entered domain rules (`"https://www.GitHub.com/org"` -> `"github.com"`).
    public static func normalize(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if trimmed.hasPrefix("*.") {
            trimmed.removeFirst(2)
        }
        let hostCandidate: String
        if trimmed.contains("://") {
            guard let host = extractHost(fromURLString: trimmed) else { return nil }
            hostCandidate = host
        } else {
            let end = trimmed.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? trimmed.endIndex
            let authority = trimmed[..<end]
            if authority.contains(":") {
                // Allow an explicit host:port when no scheme is present; reject non-web schemes like about:blank.
                let hostPort = authority.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                guard hostPort.count == 2,
                      let port = UInt16(hostPort[1]), port > 0 else { return nil }
                hostCandidate = String(hostPort[0])
            } else {
                hostCandidate = String(authority)
            }
        }
        return canonicalRuleHost(hostCandidate)
    }

    /// Extracts only the lowercased host from an HTTP(S) `AXURL` string, discarding credentials, paths, and queries.
    public static func extractHost(fromURLString raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeRange = trimmed.range(of: "://") else { return nil }
        let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        let afterScheme = trimmed[schemeRange.upperBound...]
        let authorityEnd = afterScheme.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? afterScheme.endIndex
        let authoritySlice = trimmed[..<authorityEnd]
        guard authoritySlice.utf8.count <= 1_024,
              let components = URLComponents(string: String(authoritySlice)),
              let rawHost = components.host else { return nil }
        let host = trimTrailingDots(rawHost.lowercased())
        return isValidHost(host) ? host : nil
    }

    public static func isValidDomain(_ value: String) -> Bool {
        guard value == value.lowercased(), !value.hasSuffix(".") else { return false }
        return isValidHost(value)
    }

    /// Resolves the most specific domain rule for `(bundleIdentifier, activeHost)`,
    /// falling back to the browser-wide profile (`domain == nil`) when no domain matches.
    public static func matchingProfile(
        in profiles: [DictationApplicationTextProfile],
        bundleIdentifier: String?,
        activeHost rawHost: String?
    ) -> DictationApplicationTextProfile? {
        guard let bundleIdentifier else { return nil }
        let appProfiles = profiles.filter { $0.bundleIdentifier == bundleIdentifier }
        guard !appProfiles.isEmpty else { return nil }

        if let rawHost {
            let host = trimTrailingDots(rawHost.lowercased())
            if isValidHost(host) {
                let matched = appProfiles
                    .compactMap { profile -> (DictationApplicationTextProfile, Int)? in
                        guard let rule = profile.domain, hostMatches(host, ruleDomain: rule) else { return nil }
                        return (profile, rule.utf8.count)
                    }
                    .max { $0.1 < $1.1 }
                if let winner = matched?.0 { return winner }
            }
        }
        return appProfiles.first { $0.domain == nil }
    }

    public static func hostMatches(_ host: String, ruleDomain: String) -> Bool {
        if host == ruleDomain { return true }
        guard host.utf8.count > ruleDomain.utf8.count + 1 else { return false }
        return host.hasSuffix("." + ruleDomain)
    }

    private static func canonicalRuleHost(_ rawHost: String) -> String? {
        var host = trimTrailingDots(rawHost.lowercased())
        while host.hasPrefix("www.") {
            let stripped = String(host.dropFirst(4))
            guard stripped.contains(".") else { break }
            host = stripped
        }
        return isValidHost(host) ? host : nil
    }

    private static func trimTrailingDots(_ host: String) -> String {
        var value = host
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if host == "localhost" { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard (1...63).contains(label.utf8.count),
                  label.first != "-", label.last != "-",
                  label.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
            else { return false }
        }
        guard let tld = labels.last else { return false }
        let isAlphaTLD = tld.utf8.count >= 2 && tld.utf8.allSatisfy { (97...122).contains($0) }
        let isPunycodeTLD = tld.hasPrefix("xn--") && tld.utf8.count >= 6
        return isAlphaTLD || isPunycodeTLD
    }
}
