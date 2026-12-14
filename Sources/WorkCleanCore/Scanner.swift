import Foundation

public struct ScanProgress: Sendable {
    /// Steps finished and steps in total (folders measured, git queries).
    public var done: Int
    public var total: Int
    /// Folder just measured or repository just queried.
    public var path: String
}

/// Finds what can be cleaned and how much space each thing would free.
///
/// `scan()` blocks until the scan is over and uses its own worker threads:
/// call it off the main thread, or use `scanInBackground()`. Nothing on disk
/// is changed; git is only asked read-only questions. Set `progress` before
/// starting and run one scan at a time per scanner.
public final class Scanner: @unchecked Sendable {
    public static let dependenciesGroup = "Projetos sem git"
    public static let cachesGroup = "Caches de ferramentas"

    private let config: Config
    private let threads: Int
    /// Called from worker threads, possibly several at once, as the scan advances.
    public var progress: (@Sendable (ScanProgress) -> Void)?
    /// Home folder: where caches live and which top-level folders are skipped.
    var home = NSHomeDirectory()

    private let cancelFlag = Flag()

    /// - Parameter threads: worker threads reading the disk; fewer is gentler, more is faster.
    public init(config: Config = .load(), threads: Int = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))) {
        self.config = config
        self.threads = max(1, threads)
    }

    /// Stops the scan that `scan()` is running, as soon as possible; it then
    /// returns an empty result with `cancelled` set. Does nothing when no
    /// scan is running. Safe to call from any thread.
    public func cancel() {
        cancelFlag.set(true)
    }

    /// Runs one scan. Blocking: call it off the main thread.
    public func scan() -> ScanResult {
        cancelFlag.set(false)
        return run(shouldStop: cancelFlag)
    }

    /// `scan()` for async callers: the work happens on a background queue
    /// and cancelling the task cancels the scan.
    public func scanInBackground() async -> ScanResult {
        let flag = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: self.run(shouldStop: flag))
                }
            }
        } onCancel: {
            flag.set(true)
        }
    }

    /// One tree (or one cache made of several) measured as a unit.
    private struct Unit {
        enum Role { case mainCheckout, linkedWorktree, project, cache }
        var role: Role
        var roots: [String]
        var rest: Int32 = -1
        var deps: Int32 = -1
        var repo: RepoRef?
        var linked: LinkedWorktree?
        var cache: CacheSpec?
        var depsDirs: [String] = []
        var lastModified = 0
        var files = 0
        var status: WorkingTreeStatus?
        var unsavedCommits: Int?
    }

    private struct StaleRecords {
        var repo: RepoRef
        var paths: [String]
    }

    private func run(shouldStop: Flag) -> ScanResult {
        var isCancelled: Bool { shouldStop.isSet }
        let started = Date()
        let home = Paths.canonical(self.home)
        var roots: [String] = []
        for root in config.roots.map(Paths.canonical) where !roots.contains(root) { roots.append(root) }
        func inScope(_ path: String) -> Bool { roots.contains { Paths.isInside(path, $0) } }

        let found = discover(roots: roots, home: home, shouldStop: shouldStop)

        var units: [Unit] = []
        var stale: [StaleRecords] = []
        let accountant = Accountant()
        var seenRoots = Set<String>()

        for repo in found.repos.sorted(by: { $0.gitDir < $1.gitDir }) {
            // A worktree is listed when it lies inside the searched folders
            // or belongs to a repository that does, wherever it was created.
            let repoInScope = inScope(repo.mainPath ?? repo.gitDir)
            if let main = repo.mainPath, repoInScope, seenRoots.insert(main).inserted {
                units.append(Unit(role: .mainCheckout, roots: [main], deps: accountant.newSegment(), repo: repo))
            }
            let linked = Git.linkedWorktrees(of: repo)
            // A worktree holding the home folder is not something to offer for removal.
            for worktree in linked where worktree.exists && (repoInScope || inScope(worktree.path))
                && !Paths.isInside(home, worktree.path) && seenRoots.insert(worktree.path).inserted {
                units.append(Unit(role: .linkedWorktree, roots: [worktree.path], rest: accountant.newSegment(),
                                  deps: accountant.newSegment(), repo: repo, linked: worktree))
            }
            if repoInScope {
                let gone = linked.filter(\.isSafelyStale).map(\.path)
                if !gone.isEmpty { stale.append(StaleRecords(repo: repo, paths: gone)) }
            }
        }
        for project in found.projects.sorted() where seenRoots.insert(project).inserted {
            units.append(Unit(role: .project, roots: [project], deps: accountant.newSegment()))
        }
        if config.caches {
            for cache in CacheSpec.catalog {
                let paths = cache.existingPaths(home: home).filter { seenRoots.insert($0).inserted }
                guard !paths.isEmpty else { continue }
                units.append(Unit(role: .cache, roots: paths, rest: accountant.newSegment(), cache: cache))
            }
        }

        // Each tree skips the roots of all the others, so no file is counted twice.
        var specs: [TreeSpec] = []
        var owner: [Int] = []
        for (index, unit) in units.enumerated() {
            for root in unit.roots {
                specs.append(TreeSpec(root: root, restSegment: unit.rest, depsSegment: unit.deps,
                                      orphansOnly: unit.cache?.orphansOnly ?? false))
                owner.append(index)
            }
        }

        let lock = NSLock()
        var done = 0
        var branches: [RepoRef: [String: BranchInfo]] = [:]
        var tasks: [() -> Void] = []
        let repos = Array(Set(units.compactMap { $0.role == .linkedWorktree ? $0.repo : nil }))
        let total = specs.count + repos.count + units.filter { $0.role == .linkedWorktree }.count
        let progress = self.progress
        func advance(_ path: String) {
            lock.lock()
            done += 1
            let report = ScanProgress(done: done, total: total, path: path)
            lock.unlock()
            progress?(report)
        }

        for repo in repos {
            tasks.append {
                let info = Git.branches(of: repo)
                lock.lock()
                branches[repo] = info
                lock.unlock()
                advance(repo.mainPath ?? repo.gitDir)
            }
        }
        for (index, unit) in units.enumerated() where unit.role == .linkedWorktree {
            let path = unit.roots[0], branch = unit.linked?.branch
            tasks.append {
                let status = Git.status(in: path)
                let unsaved = Git.unsavedCommits(in: path, branch: branch)
                lock.lock()
                units[index].status = status
                units[index].unsavedCommits = unsaved
                lock.unlock()
                advance(path)
            }
        }

        let walker = TreeWalker(specs: specs, excluded: seenRoots, accountant: accountant,
                                isCancelled: { shouldStop.isSet },
                                treeDone: { advance(specs[$0].root) })
        let trees = walker.run(threads: threads, tasks: tasks)
        for (index, tree) in trees.enumerated() {
            units[owner[index]].depsDirs += tree.depsDirs
            units[owner[index]].lastModified = max(units[owner[index]].lastModified, tree.lastModified)
            units[owner[index]].files += tree.files
        }

        var result = ScanResult()
        result.roots = roots
        result.home = home
        (result.volumeFree, result.volumeTotal) = Self.volumeSpace(at: home)
        if isCancelled {
            result.cancelled = true
        } else {
            let totals = accountant.finish()
            result.pools = totals.pools
            result.segmentExclusive = totals.exclusive
            result.filesSeen = units.reduce(0) { $0 + $1.files }
            result.items = buildItems(units: units, stale: stale, branches: branches, totals: totals, home: home)
            for index in result.items.indices {
                let item = result.items[index]
                result.items[index].reclaimBytes = result.reclaimable([item.id])
                result.items[index].sharedBytes = totals.pools
                    .filter { pool in pool.segments.contains(where: item.segments.contains)
                        && !pool.segments.allSatisfy(item.segments.contains) }
                    .reduce(0) { $0 + $1.bytes }
            }
            result.items = arrange(result.items)
        }
        result.finishedAt = Date()
        result.duration = result.finishedAt.timeIntervalSince(started)
        return result
    }

    /// Free and total bytes of the volume holding `path` (the home folder by default).
    public static func volumeSpace(at path: String = NSHomeDirectory()) -> (free: Int64, total: Int64) {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return (0, 0) }
        let block = Int64(info.f_bsize)
        return (Int64(info.f_bavail) * block, Int64(info.f_blocks) * block)
    }

    // MARK: - Discovery

    private static let homeSkipped: Set<String> = [
        "Library", "Applications", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
    ]
    private static let bundleSuffixes = [".app", ".framework", ".photoslibrary", ".xcodeproj", ".bundle"]

    /// Walks the roots looking for repositories and Node projects.
    /// Hidden folders are not entered: worktrees kept in places such as
    /// `~/.tool/worktrees` are reached through their repository's records.
    /// Directly inside the home folder, `Library` and the personal folders
    /// (Documents, Desktop, Downloads...) are skipped unless given as roots.
    private func discover(roots: [String], home: String, shouldStop: Flag) -> (repos: Set<RepoRef>, projects: [String]) {
        let reader = BulkDirReader()
        let excludedNames = Set(config.exclude.filter { !$0.contains("/") })
        let excludedPaths = Set(config.exclude.filter { $0.contains("/") }.map(Paths.canonical))
        var repos = Set<RepoRef>()
        var projects: [String] = []
        var visited = Set<String>()

        func visit(_ dir: String, depth: Int, insideRepo: Bool) {
            guard !shouldStop.isSet, visited.insert(dir).inserted else { return }
            var subdirs: [String] = []
            var gitIsDir = false, gitIsFile = false
            var hasPackageJSON = false, hasNodeModules = false
            var hasHead = false, hasObjects = false, hasRefs = false
            reader.read(dir) { entry in
                let name = String(cString: entry.name)
                if entry.isDirectory {
                    switch name {
                    case ".git": gitIsDir = true
                    case "node_modules": hasNodeModules = true
                    case "objects": hasObjects = true; subdirs.append(name)
                    case "refs": hasRefs = true; subdirs.append(name)
                    default: subdirs.append(name)
                    }
                } else {
                    switch name {
                    case ".git": gitIsFile = true
                    case "package.json": hasPackageJSON = true
                    case "HEAD": hasHead = true
                    default: break
                    }
                }
            }
            var insideRepo = insideRepo
            if dir == home {
                // The home folder itself is never treated as a project or a
                // checkout: measuring it would mean reading every file in it.
            } else if gitIsDir {
                repos.insert(Git.repository(gitDir: dir + "/.git"))
                insideRepo = true
            } else if gitIsFile {
                // A linked worktree is measured through its repository; a submodule belongs to its parent.
                if let repo = Git.repository(ofLinkedCheckout: dir) { repos.insert(repo) }
                return
            } else if hasHead, hasObjects, hasRefs {
                repos.insert(RepoRef(gitDir: dir, mainPath: nil))
                return
            } else if hasNodeModules, hasPackageJSON, !insideRepo {
                projects.append(dir)
                return
            }
            // Inside a checkout the search goes on only to find repositories
            // cloned inside it; its own dependencies are found when it is measured.
            guard depth < config.maxDepth else { return }
            for name in subdirs {
                if name.hasPrefix(".") || excludedNames.contains(name) { continue }
                if dir == home, Self.homeSkipped.contains(name) { continue }
                if Self.bundleSuffixes.contains(where: name.hasSuffix) { continue }
                let child = dir + "/" + name
                if excludedPaths.contains(child) { continue }
                visit(child, depth: depth + 1, insideRepo: insideRepo)
            }
        }

        for root in roots {
            visit(root, depth: 0, insideRepo: false)
        }
        return (repos, projects)
    }

    // MARK: - Items

    private func buildItems(units: [Unit], stale: [StaleRecords], branches: [RepoRef: [String: BranchInfo]],
                            totals: Accountant.Totals, home: String) -> [Item] {
        let now = Date()
        let staleAfter = TimeInterval(config.staleDays) * 86_400
        func isIdle(_ date: Date?) -> Bool {
            guard let date else { return false }
            return now.timeIntervalSince(date) >= staleAfter
        }

        // Two repositories may share a folder name: tell them apart by path.
        var nameCount: [String: Int] = [:]
        for repo in Set(units.compactMap(\.repo) + stale.map(\.repo)) { nameCount[repo.name, default: 0] += 1 }
        func groupName(_ repo: RepoRef) -> String {
            nameCount[repo.name, default: 0] > 1 ? "\(repo.name) (\(Fmt.tilde(repo.mainPath ?? repo.gitDir)))" : repo.name
        }

        var items: [Item] = []
        for unit in units {
            let root = unit.roots[0]
            var activity = unit.lastModified
            if let linked = unit.linked {
                // What the reflog says, not when its file was written: `git gc`
                // rewrites every worktree's reflog without anyone using them.
                activity = max(activity, Git.lastReflogTime(linked.adminDir + "/logs/HEAD"), Paths.modified(linked.adminDir + "/HEAD"))
            } else if let repo = unit.repo {
                activity = max(activity, Git.lastReflogTime(repo.gitDir + "/logs/HEAD"))
            }
            let lastActivity = activity > 0 ? Date(timeIntervalSince1970: TimeInterval(activity)) : nil
            let depsApparent = unit.deps >= 0 ? totals.apparent[Int(unit.deps)] : 0

            switch unit.role {
            case .cache:
                guard let cache = unit.cache else { continue }
                var item = Item(id: "cache:" + cache.key, kind: .cache, group: Self.cachesGroup,
                                title: cache.title, path: root)
                item.targets = unit.roots
                item.orphansOnly = cache.orphansOnly
                item.segments = [unit.rest]
                item.apparentBytes = totals.apparent[Int(unit.rest)]
                item.lastActivity = lastActivity
                item.notes = [cache.note]
                // A cache written to lately is in use: cleaning it only makes the tool fill it again.
                item.suggested = cache.suggested && isIdle(lastActivity)
                items.append(item)

            case .mainCheckout, .project:
                guard !unit.depsDirs.isEmpty else { continue }
                let isProject = unit.role == .project
                var item = Item(id: "deps:" + root, kind: .dependencies,
                                group: unit.repo.map(groupName) ?? Self.dependenciesGroup,
                                title: isProject ? "node_modules · " + Fmt.tilde(root) : "node_modules · checkout principal",
                                path: root)
                item.targets = unit.depsDirs.sorted()
                item.segments = [unit.deps]
                item.apparentBytes = depsApparent
                item.lastActivity = lastActivity
                item.notes = dependencyNotes(unit, lastActivity: lastActivity, now: now)
                item.suggested = isIdle(lastActivity)
                items.append(item)

            case .linkedWorktree:
                guard let repo = unit.repo, let linked = unit.linked else { continue }
                var state = WorktreeState(name: linked.name, branch: linked.branch)
                state.changedFiles = unit.status?.changed
                state.untrackedFiles = unit.status?.untracked
                state.unsavedCommits = unit.unsavedCommits
                state.locked = linked.locked
                state.hasSubmodules = linked.hasSubmodules
                if let branch = linked.branch, let info = branches[repo]?[branch] {
                    state.hasUpstream = info.hasUpstream
                    state.upstreamGone = info.upstreamGone
                    state.ahead = info.ahead
                    state.merged = info.merged
                }
                var item = Item(id: "wt:" + root, kind: .worktree, group: groupName(repo),
                                title: linked.branch ?? "HEAD solto · " + linked.name, path: root)
                item.repository = repo.mainPath ?? repo.gitDir
                item.worktree = state
                item.segments = [unit.rest, unit.deps]
                item.apparentBytes = totals.apparent[Int(unit.rest)] + depsApparent
                item.lastActivity = lastActivity
                (item.risk, item.notes) = Self.assess(state)
                // Suggest only what is finished and has been left alone for a while.
                item.suggested = item.risk == .safe && isIdle(lastActivity)
                items.append(item)

                if !unit.depsDirs.isEmpty {
                    var deps = Item(id: "deps:" + root, kind: .dependencies, group: item.group,
                                    title: "só o node_modules", path: root)
                    deps.targets = unit.depsDirs.sorted()
                    deps.parentID = item.id
                    deps.segments = [unit.deps]
                    deps.apparentBytes = depsApparent
                    deps.lastActivity = lastActivity
                    deps.notes = dependencyNotes(unit, lastActivity: nil, now: now)
                    deps.suggested = isIdle(lastActivity)
                    items.append(deps)
                }
            }
        }

        for record in stale {
            let repo = record.repo
            var item = Item(id: "stale:" + repo.gitDir, kind: .staleRecords, group: groupName(repo),
                            title: Fmt.count(record.paths.count, "registro de worktree apagada", "registros de worktrees apagadas"),
                            path: repo.mainPath ?? repo.gitDir)
            item.repository = repo.mainPath ?? repo.gitDir
            item.targets = record.paths
            item.notes = ["a pasta já não existe; só limpa a lista do git"]
            item.suggested = true
            items.append(item)
        }
        return items
    }

    private func dependencyNotes(_ unit: Unit, lastActivity: Date?, now: Date) -> [String] {
        var notes: [String] = []
        if unit.depsDirs.count > 1 { notes.append("\(unit.depsDirs.count) pastas") }
        if let lastActivity { notes.append("projeto mexido " + Fmt.age(lastActivity, now: now)) }
        return notes
    }

    /// Whether removing a worktree could lose work, with the reasons.
    static func assess(_ state: WorktreeState) -> (Risk, [String]) {
        var notes: [String] = []
        var risk = Risk.safe
        if state.locked {
            notes.append("trancada (git worktree lock)")
        }
        switch (state.changedFiles, state.untrackedFiles) {
        case (0?, 0?):
            notes.append("sem alterações")
        case let (changed?, untracked?):
            risk = .caution
            if changed > 0 { notes.append(Fmt.count(changed, "arquivo alterado", "arquivos alterados")) }
            if untracked > 0 { notes.append(Fmt.count(untracked, "arquivo não rastreado", "arquivos não rastreados")) }
        default:
            risk = .caution
            notes.append("estado desconhecido")
        }
        switch state.unsavedCommits {
        case nil:
            risk = .caution
            notes.append("commits não verificados")
        case 0?:
            break
        case let count?:
            risk = .caution
            notes.append(state.branch == nil
                ? Fmt.count(count, "commit que nenhuma branch guarda", "commits que nenhuma branch guarda")
                : Fmt.count(count, "commit só nesta branch local", "commits só nesta branch local"))
        }
        if state.hasSubmodules {
            risk = .caution
            notes.append("contém submódulos (o git só remove com --force)")
        }
        if state.branch != nil {
            if state.upstreamGone {
                notes.append("branch remota apagada")
            } else if state.merged {
                notes.append("já mesclada")
            } else if !state.hasUpstream {
                notes.append("nunca enviada")
            } else if state.ahead > 0 {
                notes.append(Fmt.count(state.ahead, "commit não enviado", "commits não enviados"))
            }
        }
        return (state.locked ? .blocked : risk, notes)
    }

    /// Hides dependency and cache entries too small to matter, then orders
    /// groups and items by how much they free, keeping children under their worktree.
    private func arrange(_ items: [Item]) -> [Item] {
        let kept = items.filter { item in
            switch item.kind {
            case .worktree, .staleRecords: return true
            case .dependencies, .cache: return item.reclaimBytes + item.sharedBytes >= max(config.minBytes, 1)
            }
        }
        var groupTotals: [String: Int64] = [:]
        for item in kept where item.parentID == nil { groupTotals[item.group, default: 0] += item.reclaimBytes }
        let children = Dictionary(grouping: kept.filter { $0.parentID != nil }, by: { $0.parentID! })
        let parents = kept.filter { $0.parentID == nil }.sorted { a, b in
            if a.group != b.group {
                let (ta, tb) = (groupTotals[a.group, default: 0], groupTotals[b.group, default: 0])
                return ta != tb ? ta > tb : a.group < b.group
            }
            return a.reclaimBytes != b.reclaimBytes ? a.reclaimBytes > b.reclaimBytes : a.title < b.title
        }
        return parents.flatMap { [$0] + (children[$0.id] ?? []) }
    }
}

/// A boolean that can be set and read from any thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}
