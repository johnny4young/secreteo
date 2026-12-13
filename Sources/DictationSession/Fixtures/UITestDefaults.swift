import Foundation

/// Per-launch preference overrides for the disposable XCUITest process.
///
/// A disposable launch shares the Debug identity's defaults with Xcode runs, so tests
/// pass a JSON object through the environment. Its values are merged into
/// `NSArgumentDomain`, the highest-priority volatile domain, before app services
/// read preferences. Nothing is persisted.
enum UITestDefaults {
    static let environmentKey = "SECRETEO_UI_TEST_DEFAULTS"

    static func installIfNeeded(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) {
        guard arguments.contains("-use-temp-store"),
            let raw = environment[environmentKey],
            let data = raw.data(using: .utf8),
            let overrides = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        else { return }

        let argumentDomain = UserDefaults.argumentDomain
        var values = defaults.volatileDomain(forName: argumentDomain)
        values.merge(overrides) { _, override in override }
        defaults.setVolatileDomain(values, forName: argumentDomain)
    }
}
