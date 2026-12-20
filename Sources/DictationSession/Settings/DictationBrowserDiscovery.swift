import AppKit
import CoreFoundation
import DictationKit
import Foundation

/// Pure discovery of installed HTTP/HTTPS browsers for Settings, reading Info.plist directly
/// from disk without caching NSBundle instances or keeping long-lived workspace observers.
struct DictationBrowserDiscovery: Sendable {
    var webHandlers: @Sendable () -> [URL]
    var preferredApplicationURL: @Sendable (String) -> URL?
    var applicationDirectories: @Sendable () -> [URL]
    var infoDictionary: @Sendable (URL) -> [String: Any]?
    var ownBundleIdentifier: @Sendable () -> String?

    init(
        webHandlers: @escaping @Sendable () -> [URL],
        preferredApplicationURL: @escaping @Sendable (String) -> URL?,
        applicationDirectories: @escaping @Sendable () -> [URL],
        infoDictionary: @escaping @Sendable (URL) -> [String: Any]?,
        ownBundleIdentifier: @escaping @Sendable () -> String? = { Bundle.main.bundleIdentifier }
    ) {
        self.webHandlers = webHandlers
        self.preferredApplicationURL = preferredApplicationURL
        self.applicationDirectories = applicationDirectories
        self.infoDictionary = infoDictionary
        self.ownBundleIdentifier = ownBundleIdentifier
    }

    static let live = Self(
        webHandlers: {
            var urls: [URL] = []
            for sample in ["https://example.com", "http://example.com"] {
                if let target = URL(string: sample) {
                    urls.append(contentsOf: NSWorkspace.shared.urlsForApplications(toOpen: target))
                }
            }
            return urls
        },
        preferredApplicationURL: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        applicationDirectories: { FileManager.default.urls(for: .applicationDirectory, in: .allDomainsMask) },
        infoDictionary: { CFBundleCopyInfoDictionaryForURL($0 as CFURL) as? [String: Any] }
    )

    func discover() -> [String: URL] {
        let allowedRoots = Self.allowedDirectoryPrefixes(from: applicationDirectories())
        guard !allowedRoots.isEmpty else { return [:] }
        let ownID = ownBundleIdentifier()
        var seen: Set<String> = []
        var result: [String: URL] = [:]

        for candidateURL in webHandlers() {
            guard let candidateInfo = infoDictionary(candidateURL),
                  let bundleID = candidateInfo["CFBundleIdentifier"] as? String,
                  DictationTextPreferences.isValidBundleIdentifier(bundleID),
                  bundleID != ownID,
                  seen.insert(bundleID).inserted
            else { continue }

            guard let preferredURL = preferredApplicationURL(bundleID),
                  Self.isNonNestedApplication(preferredURL, underAnyOf: allowedRoots)
            else { continue }

            let info = preferredURL == candidateURL ? candidateInfo : infoDictionary(preferredURL)
            guard let info,
                  (info["CFBundleIdentifier"] as? String) == bundleID,
                  !Self.plistBool(info["LSUIElement"]),
                  !Self.plistBool(info["LSBackgroundOnly"]),
                  Self.declaresPrimaryWebScheme(in: info),
                  DictationProfilePreset.suggested(for: bundleID) == nil
            else { continue }

            result[bundleID] = preferredURL
        }
        return result
    }

    private static func allowedDirectoryPrefixes(from directories: [URL]) -> Set<String> {
        var prefixes: Set<String> = []
        for directory in directories {
            prefixes.insert(directoryPrefix(directory.standardizedFileURL))
            prefixes.insert(directoryPrefix(directory.resolvingSymlinksInPath().standardizedFileURL))
        }
        return prefixes
    }

    private static func directoryPrefix(_ url: URL) -> String {
        let path = url.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    private static func isNonNestedApplication(_ url: URL, underAnyOf prefixes: Set<String>) -> Bool {
        let candidates = [url.standardizedFileURL, url.resolvingSymlinksInPath().standardizedFileURL]
        for candidate in candidates where candidate.pathExtension.lowercased() == "app" {
            let fullPath = candidate.path
            for prefix in prefixes where fullPath.hasPrefix(prefix) {
                let relative = fullPath.dropFirst(prefix.count)
                let components = relative.split(separator: "/")
                // Reject helper .app bundles embedded inside another application's Contents/.
                let isNestedApp = components.dropLast().contains { $0.lowercased().hasSuffix(".app") }
                if !components.isEmpty, !isNestedApp {
                    return true
                }
            }
        }
        return false
    }

    private static func declaresPrimaryWebScheme(in info: [String: Any]) -> Bool {
        guard let urlTypes = info["CFBundleURLTypes"] as? [Any] else { return false }
        for case let entry as [String: Any] in urlTypes {
            guard let schemes = entry["CFBundleURLSchemes"] as? [Any] else { continue }
            let handlesWeb = schemes.contains { raw in
                guard let scheme = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                else { return false }
                return scheme == "http" || scheme == "https"
            }
            guard handlesWeb else { continue }
            guard let rawRank = entry["LSHandlerRank"] else { return true }
            if let rank = (rawRank as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               rank == "default" || rank == "owner" {
                return true
            }
        }
        return false
    }

    private static func plistBool(_ raw: Any?) -> Bool {
        if let number = raw as? NSNumber { return number.boolValue }
        if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return text == "1" || text == "yes" || text == "true"
        }
        return false
    }
}
