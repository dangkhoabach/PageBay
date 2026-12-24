import Foundation

/// The app's own language, chosen in Settings apart from the system's. Views
/// follow it through `\.locale` on the root views.
enum AppLocale: String, CaseIterable, Identifiable {
    case en, vi

    var id: Self { self }
    var locale: Locale { Locale(identifier: rawValue) }

    static var systemDefault: AppLocale { Locale.current.language.languageCode?.identifier == "vi" ? .vi : .en }

    @MainActor static var selected: AppLocale { SettingsStore.shared.settings.language.flatMap(AppLocale.init) ?? systemDefault }

    /// For text built as a `String`: `String(localized:)` alone reads the
    /// system's language and ignores `\.locale`.
    @MainActor static var bundle: Bundle {
        Bundle.main.path(forResource: selected.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }
}

extension Int {
    /// "9.6 MB", with the comma or point of the app's language.
    @MainActor var asFileSize: String {
        formatted(.byteCount(style: .file).locale(AppLocale.selected.locale))
    }
}
