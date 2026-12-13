import SwiftUI

private struct AppLocaleModifier: ViewModifier {
    @AppStorage(AppLanguage.storageKey) private var appLanguageRaw = AppLanguage.system.rawValue

    func body(content: Content) -> some View {
        content.environment(\.locale, AppLanguage.fromStorage(appLanguageRaw).locale)
    }
}

extension View {
    func secreteoLocalized() -> some View {
        modifier(AppLocaleModifier())
    }
}
