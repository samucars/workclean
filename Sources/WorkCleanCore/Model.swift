import Foundation

public enum ItemKind: String, Codable, Sendable, CaseIterable {
    /// A linked git worktree (the whole folder goes away).
    case worktree
    /// The `node_modules` folders of one checkout or project.
    case dependencies
    /// Worktrees git still lists although their folder is gone.
    case staleRecords
    /// A package manager or tool cache.
    case cache
}

public enum Risk: String, Codable, Sendable {
    /// Nothing is lost: everything can be downloaded or rebuilt.
    case safe
    /// Cleaning may lose work (uncommitted or untracked files, commits that
    /// exist nowhere else). Only cleaned when the caller explicitly allows it.
    case caution
    /// Never cleaned (locked worktree): the owner has to unlock it first.
    case blocked
}

/// What git knows about a linked worktree.
public struct WorktreeState: Codable, Sendable, Equatable {
    /// Name of the record under `<git dir>/worktrees`.
    public var name: String
    /// Branch checked out; nil for a detached HEAD.
    public var branch: String?
    /// Tracked files with uncommitted changes (staged or not); nil when git could not tell.
    public var changedFiles: Int?
    /// Files git does not track and does not ignore; nil when git could not tell.
    public var untrackedFiles: Int?
    /// Commits reachable from HEAD that are on no remote and on no other
    /// local branch; nil when git could not tell.
    public var unsavedCommits: Int?
    public var hasUpstream = false
    public var upstreamGone = false
    /// Commits not pushed to the upstream branch.
    public var ahead = 0
    /// The branch is merged into the repository's main line.
    public var merged = false
    /// Submodules are checked out inside it. Their repositories live in the
    /// worktree's record and go away with it; git only removes it with `--force`.
    public var hasSubmodules = false
    public var locked = false

    public init(name: String, branch: String? = nil) {
        self.name = name
        self.branch = branch
    }
}

/// One thing that can be cleaned.
public struct Item: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var kind: ItemKind
    /// Heading the item is listed under (repository name, "Caches"...).
    public var group: String
    public var title: String
    /// Folder the item is about, for display.
    public var path: String
    /// Folders deleted when cleaning (dependencies and caches), or the
    /// vanished worktree folders whose records are dropped (stale records).
    public var targets: [String] = []
    /// Main checkout, or the git directory of a bare repository (worktrees).
    public var repository: String?
    /// Safety state; set for worktrees only.
    public var worktree: WorktreeState?
    /// The worktree item this one sits inside, if any. Cleaning the parent
    /// cleans this one too.
    public var parentID: String?
    /// Remove only files nothing else references (package store).
    public var orphansOnly = false
    /// Accounting units of this item; see `ScanResult.reclaimable`.
    public var segments: [Int32] = []
    /// Bytes allocated on disk, as Finder shows them (hard links counted once per link).
    public var apparentBytes: Int64 = 0
    /// Bytes freed by cleaning this item alone.
    public var reclaimBytes: Int64 = 0
    /// Bytes this item shares with other items (clones, hard links): freed
    /// only when every item sharing them is cleaned in the same run.
    public var sharedBytes: Int64 = 0
    /// Newest change seen inside the item (dependency folders and git's own
    /// folder excluded), or the last commit, checkout or merge git logged for it.
    public var lastActivity: Date?
    /// Short remarks for display.
    public var notes: [String] = []
    public var risk: Risk = .safe
    /// Safe and untouched for `Config.staleDays`: a front end may preselect
    /// it. Never set for a risky worktree, for anything changed more
    /// recently, or for a cache that needs a manual step to come back.
    public var suggested = false

    /// Cleaning this item can lose work. A front end must never select it by default.
    public var isRisky: Bool { risk != .safe }
}

/// What one scan found. Only a `Scanner` can fill it in, and a `Cleaner`
/// only deletes what is listed here.
public struct ScanResult: Encodable, Sendable {
    /// Findings, grouped: biggest group first, biggest item first inside it,
    /// children right after their parent.
    public internal(set) var items: [Item] = []
    /// Space shared between several items; see `reclaimable`.
    public internal(set) var pools: [Pool] = []
    public internal(set) var segmentExclusive: [Int64] = []
    /// Canonical folders that were searched.
    public internal(set) var roots: [String] = []
    /// Home folder the caches were looked up in.
    public internal(set) var home = ""
    public internal(set) var finishedAt = Date()
    public internal(set) var duration: TimeInterval = 0
    public internal(set) var filesSeen = 0
    /// The scan was cancelled; `items` is empty.
    public internal(set) var cancelled = false
    public internal(set) var volumeFree: Int64 = 0
    public internal(set) var volumeTotal: Int64 = 0

    public init() {}

    /// Space freed by cleaning exactly these items together. This is more
    /// than the sum of the items when they share data only among themselves
    /// (clones and hard links), and never counts the same file twice.
    public func reclaimable<S: Sequence>(_ ids: S) -> Int64 where S.Element == String {
        let wanted = Set(ids)
        var segments = Set<Int32>()
        for item in items where wanted.contains(item.id) {
            segments.formUnion(item.segments)
        }
        guard !segments.isEmpty else { return 0 }
        var total: Int64 = 0
        for segment in segments where segment >= 0 && Int(segment) < segmentExclusive.count {
            total += segmentExclusive[Int(segment)]
        }
        for pool in pools where pool.segments.allSatisfy(segments.contains) {
            total += pool.bytes
        }
        return total
    }

    public func item(id: String) -> Item? { items.first { $0.id == id } }

    public var suggestedIDs: [String] { items.filter(\.suggested).map(\.id) }

    /// Everything that can be cleaned without losing work.
    public var safeIDs: [String] { items.filter { !$0.isRisky }.map(\.id) }
}
