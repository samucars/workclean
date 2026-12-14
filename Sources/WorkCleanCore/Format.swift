import Foundation

public enum Fmt {
    /// Decimal units, like Finder: "512 B", "12 KB", "3,4 MB", "1,25 GB"
    /// ("3.4 MB", "1.25 GB" in English).
    public static func bytes(_ value: Int64, in language: Language = .current) -> String {
        let n = Double(max(value, 0))
        switch n {
        case ..<1_000: return "\(Int(n)) B"
        case ..<999_500: return "\(Int((n / 1_000).rounded())) KB"
        case ..<999_950_000: return decimal(n / 1_000_000, digits: n < 99_950_000 ? 1 : 0, in: language) + " MB"
        default: return decimal(n / 1_000_000_000, digits: n < 9_995_000_000 ? 2 : 1, in: language) + " GB"
        }
    }

    /// A number with a fixed count of decimals and the language's decimal separator.
    public static func decimal(_ value: Double, digits: Int, in language: Language = .current) -> String {
        let text = String(format: "%.\(digits)f", value)
        return language == .portuguese ? text.replacingOccurrences(of: ".", with: ",") : text
    }

    /// "hoje", "há 3 dias", "há 5 semanas", "há 4 meses", "há 2 anos";
    /// "today", "3 days ago"… in English.
    public static func age(_ date: Date, now: Date = Date(), in language: Language = .current) -> String {
        let days = Int(now.timeIntervalSince(date) / 86_400)
        func ago(_ n: Int, _ one: String, _ many: String) -> String {
            language.text("há \(n) \(n == 1 ? one : many)", "\(n) \(n == 1 ? one : many) ago")
        }
        switch days {
        case ..<1: return language.text("hoje", "today")
        case ..<14: return ago(days, language.text("dia", "day"), language.text("dias", "days"))
        case ..<60: return ago(days / 7, language.text("semana", "week"), language.text("semanas", "weeks"))
        case ..<730: return ago(days / 30, language.text("mês", "month"), language.text("meses", "months"))
        default: return ago(days / 365, language.text("ano", "year"), language.text("anos", "years"))
        }
    }

    /// Replaces the home directory with `~`.
    public static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public static func count(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n) \(n == 1 ? one : many)"
    }

    /// Parses "500", "50MB", "1.5gb" into bytes (decimal units). Nil when it is not a size.
    public static func parseBytes(_ text: String) -> Int64? {
        let lower = text.lowercased().replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        let units: [(String, Double)] = [("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("g", 1e9), ("m", 1e6), ("k", 1e3), ("b", 1)]
        var digits = lower
        var factor = 1.0
        if let unit = units.first(where: { lower.hasSuffix($0.0) }) {
            digits = String(lower.dropLast(unit.0.count)).trimmingCharacters(in: .whitespaces)
            factor = unit.1
        }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber || $0 == "." }),
              let number = Double(digits), number * factor < 9e18 else { return nil }
        return Int64(number * factor)
    }
}

public enum WorkClean {
    /// Version shown by both front ends. Local builds say "0.0.0-dev"; the
    /// release workflow writes the number of the release it builds here.
    public static let version = "0.0.0-dev"
}
