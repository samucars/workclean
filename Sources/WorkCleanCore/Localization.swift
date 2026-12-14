import Foundation

/// The language WorkClean speaks: Portuguese when the system's first
/// preferred language is Portuguese, English otherwise.
public enum Language: String, Sendable {
    case portuguese = "pt"
    case english = "en"

    /// Decided once per process. `WORKCLEAN_LANG=pt|en` overrides the
    /// system's choice (tests, or a terminal in another language).
    public static let current = resolve(override: ProcessInfo.processInfo.environment["WORKCLEAN_LANG"],
                                        preferred: Locale.preferredLanguages)

    /// The language for an override (`pt`, `pt-BR`, `en`…) or, without a
    /// valid one, for the user's preferred languages, most preferred first.
    static func resolve(override: String?, preferred: [String]) -> Language {
        if let override, let language = language(of: override) { return language }
        return preferred.first.flatMap(language(of:)) == .portuguese ? .portuguese : .english
    }

    private static func language(of code: String) -> Language? {
        let base = code.lowercased().prefix { $0.isLetter }
        switch base {
        case "pt": return .portuguese
        case "en": return .english
        default: return nil
        }
    }

    /// Picks the text written for this language.
    public func text(_ portuguese: String, _ english: String) -> String {
        self == .portuguese ? portuguese : english
    }
}

/// The text for `Language.current`: `L("Limpar…", "Clean…")`.
public func L(_ portuguese: String, _ english: String) -> String {
    Language.current.text(portuguese, english)
}
