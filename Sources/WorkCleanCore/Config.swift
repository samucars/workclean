import Foundation

/// Settings shared by the app and the command line tool, kept in
/// `~/.config/workclean/config.json`. Missing keys fall back to the defaults.
public struct Config: Codable, Sendable, Equatable {
    /// Folders searched for git repositories and Node projects.
    public var roots: [String] = ["~"]
    /// Folder names or paths never entered while searching.
    public var exclude: [String] = []
    /// How deep below each root to look for projects.
    public var maxDepth = 6
    /// Days without changes before an item is suggested for cleaning.
    public var staleDays = 14
    /// Also look at package manager and tool caches.
    public var caches = true
    /// Dependencies and caches freeing less than this are not listed.
    public var minBytes: Int64 = 5_000_000
    /// Hours between automatic scans in the menu bar app; 0 turns them off.
    public var scanIntervalHours: Double = 6

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Config()
        roots = try values.decodeIfPresent([String].self, forKey: .roots) ?? defaults.roots
        exclude = try values.decodeIfPresent([String].self, forKey: .exclude) ?? defaults.exclude
        maxDepth = try values.decodeIfPresent(Int.self, forKey: .maxDepth) ?? defaults.maxDepth
        staleDays = try values.decodeIfPresent(Int.self, forKey: .staleDays) ?? defaults.staleDays
        caches = try values.decodeIfPresent(Bool.self, forKey: .caches) ?? defaults.caches
        minBytes = try values.decodeIfPresent(Int64.self, forKey: .minBytes) ?? defaults.minBytes
        scanIntervalHours = try values.decodeIfPresent(Double.self, forKey: .scanIntervalHours) ?? defaults.scanIntervalHours
    }

    public static var fileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/workclean/config.json")
    }

    /// The saved settings, or the defaults when there is no readable file.
    public static func load(from url: URL = Config.fileURL) -> Config {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Config.self, from: data) else { return Config() }
        return config
    }

    public func save(to url: URL = Config.fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

enum Paths {
    static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// Absolute path with symlinks resolved; the standardized path when the
    /// file does not exist.
    static func canonical(_ path: String) -> String {
        let expanded = expand(path)
        if let resolved = realpath(expanded, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return (expanded as NSString).standardizingPath
    }

    static func modified(_ path: String) -> Int {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mtimespec.tv_sec : 0
    }

    static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Whether `path` is `root` or lies inside it. Both must be canonical.
    static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || root == "/" || path.hasPrefix(root + "/")
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }
}
