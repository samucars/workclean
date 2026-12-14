import Foundation
import WorkCleanCore

/// Where the app and its helper keep their files.
enum Env {
    /// `WORKCLEAN_CONFIG=/path/config.json` replaces `~/.config/workclean/config.json`.
    /// The last scan is then stored beside that file, so a test set-up never
    /// touches the real one.
    static let configOverride: String? = {
        guard let path = ProcessInfo.processInfo.environment["WORKCLEAN_CONFIG"], !path.isEmpty else { return nil }
        return (path as NSString).expandingTildeInPath
    }()

    static var configURL: URL {
        configOverride.map { URL(fileURLWithPath: $0) } ?? Config.fileURL
    }

    static var snapshotURL: URL {
        if let configOverride {
            return URL(fileURLWithPath: configOverride).deletingLastPathComponent().appendingPathComponent("last-scan.json")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return support.appendingPathComponent("WorkClean/last-scan.json")
    }

    static func loadConfig() -> Config { Config.load(from: configURL) }
}

/// What the app asks the cleaning helper to delete (JSON on its standard input).
struct CleanRequest: Codable {
    struct Target: Codable {
        var id: String
        var kind: ItemKind
        var title: String
        var path: String
    }

    var targets: [Target]
    /// Ids the owner explicitly accepted losing work on. Anything else that
    /// turns out to be risky when checked again is left alone.
    var risky: [String]
}

/// What the cleaning helper did (one JSON line on its standard output).
struct CleanResult: Codable {
    struct Outcome: Codable {
        var id: String
        var title: String
        var path: String
        var ok: Bool
        var freed: Int64
        var message: String?
    }

    var outcomes: [Outcome] = []
    /// Space freed by everything that was removed, by the fresh scan's accounting.
    var freedBytes: Int64 = 0
    var volumeFreeBefore: Int64 = 0
    var volumeFreeAfter: Int64 = 0

    var failures: [Outcome] { outcomes.filter { !$0.ok } }
    var cleanedIDs: [String] { outcomes.filter(\.ok).map(\.id) }
}

extension Fmt {
    /// "agora há pouco", "há 12 min", "há 3 h" ("just now", "12 min ago",
    /// "3 h ago"), then the core's day-based wording.
    static func elapsed(since date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        switch seconds {
        case ..<90: return L("agora há pouco", "just now")
        case ..<3_600: return L("há \(Int(seconds / 60)) min", "\(Int(seconds / 60)) min ago")
        case ..<86_400: return L("há \(Int(seconds / 3_600)) h", "\(Int(seconds / 3_600)) h ago")
        default: return Fmt.age(date, now: now)
        }
    }
}
