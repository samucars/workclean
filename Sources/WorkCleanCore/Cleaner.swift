import Foundation

/// What happened to one item that was asked to be cleaned.
public struct CleanOutcome: Sendable {
    /// The id that was asked for.
    public var id: String
    /// The scanned item; nil when the id is not in the scan.
    public var item: Item?
    public var ok: Bool
    /// Bytes this item freed, by the scan's accounting (shared data counts
    /// for the item that removed its last user). 0 when it failed.
    public var freedBytes: Int64
    /// Why it failed, or a remark about what was done.
    public var message: String?
}

public struct CleanReport: Sendable {
    public var outcomes: [CleanOutcome] = []
    /// Sum of the outcomes' `freedBytes`.
    public var freedBytes: Int64 = 0
    /// Free space of the home volume measured before and after. The
    /// difference also reflects whatever else used the disk meanwhile, and
    /// stays small while snapshots still hold the deleted files.
    public var volumeFreeBefore: Int64 = 0
    public var volumeFreeAfter: Int64 = 0

    public var failures: [CleanOutcome] { outcomes.filter { !$0.ok } }
}

/// Removes items found by a scan, permanently (nothing goes to the Trash).
///
/// It only accepts ids of the scan it was created with, and checks every
/// item again right before deleting it, because the scan may be hours old.
/// Asking for confirmation is the caller's job. `clean` blocks: call it off
/// the main thread. Use one cleaner at a time.
public final class Cleaner {
    /// Also remove worktrees whose removal loses work (`Risk.caution`),
    /// passing `--force` to git when needed. Locked worktrees are never removed.
    public var allowLoss = false
    /// Called on the calling thread before each item is cleaned.
    public var progress: ((Item) -> Void)?

    private let scan: ScanResult

    /// Why a locked worktree is refused.
    public static let lockedMessage = L("está trancada (git worktree lock)", "is locked (git worktree lock)")

    public init(scan: ScanResult) {
        self.scan = scan
    }

    /// Cleans the items with these ids, worktrees first. An item whose parent
    /// worktree was removed in the same call is covered by the parent's outcome.
    public func clean(ids: [String]) -> CleanReport {
        var report = CleanReport()
        report.volumeFreeBefore = Scanner.volumeSpace(at: scan.home).free

        var wanted: [String] = []
        for id in ids where !wanted.contains(id) { wanted.append(id) }
        var items: [Item] = []
        for id in wanted {
            if let item = scan.item(id: id) {
                items.append(item)
            } else {
                report.outcomes.append(CleanOutcome(id: id, item: nil, ok: false, freedBytes: 0,
                                                    message: L("não veio desta varredura", "not from this scan")))
            }
        }

        // Worktrees first: removing one takes its node_modules along. Caches
        // last: a package store only lets go of what nothing uses any more.
        let order: [ItemKind] = [.worktree, .dependencies, .staleRecords, .cache]
        var cleaned: [String] = []
        for kind in order {
            for item in items where item.kind == kind {
                if let parent = item.parentID, cleaned.contains(parent) { continue }
                progress?(item)
                let failure: String?
                var remark: String?
                switch kind {
                case .worktree: (failure, remark) = removeWorktree(item)
                case .staleRecords: failure = dropRecords(item)
                case .dependencies, .cache: failure = removeFolders(item)
                }
                var freed: Int64 = 0
                if failure == nil {
                    let before = scan.reclaimable(cleaned)
                    cleaned.append(item.id)
                    freed = scan.reclaimable(cleaned) - before
                }
                report.outcomes.append(CleanOutcome(id: item.id, item: item, ok: failure == nil, freedBytes: freed,
                                                    message: failure ?? remark))
            }
        }
        report.freedBytes = report.outcomes.reduce(0) { $0 + $1.freedBytes }
        report.volumeFreeAfter = Scanner.volumeSpace(at: scan.home).free
        return report
    }

    private func gitArguments(for repository: String) -> [String] {
        Paths.isDirectory(repository + "/.git") ? ["-C", repository] : ["--git-dir", repository]
    }

    private func gitDirectory(of repository: String) -> String {
        Paths.isDirectory(repository + "/.git") ? repository + "/.git" : repository
    }

    private func gitError(_ output: Git.Output?) -> String {
        guard let output else { return L("não foi possível executar o git", "could not run git") }
        return output.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? L("git falhou (\(output.status))", "git failed (\(output.status))")
    }

    // MARK: - Worktrees

    /// Returns the reason it was not removed (nil on success) and a remark.
    private func removeWorktree(_ item: Item) -> (failure: String?, remark: String?) {
        guard let repository = item.repository, let state = item.worktree else {
            return (L("worktree sem repositório conhecido", "worktree with no known repository"), nil)
        }
        if item.risk == .blocked { return (Self.lockedMessage, nil) }
        if item.isRisky, !allowLoss { return (L("tem trabalho que seria perdido; exige liberação explícita", "has work that would be lost; needs explicit permission"), nil) }

        // The record is read again: git decides what this folder is, not the scan.
        let repo = Git.repository(gitDir: gitDirectory(of: repository))
        guard Paths.canonical(item.path) == item.path,
              let record = Git.linkedWorktrees(of: repo).first(where: { $0.name == state.name }),
              record.exists, record.path == item.path else {
            // A main checkout has a `.git` folder and no record: it never gets here.
            return (L("não é mais uma worktree vinculada deste repositório", "is no longer a linked worktree of this repository"), nil)
        }
        if record.locked { return (Self.lockedMessage, nil) }

        let status = Git.status(in: item.path)
        let dirty = status.map { $0.changed + $0.untracked }
        if !allowLoss {
            guard let dirty else { return (L("não foi possível confirmar se há alterações", "could not confirm whether there are changes"), nil) }
            guard dirty == 0 else {
                return (Fmt.count(dirty, L("arquivo alterado ou não rastreado", "changed or untracked file"),
                                  L("arquivos alterados ou não rastreados", "changed or untracked files")), nil)
            }
            guard let unsaved = Git.unsavedCommits(in: item.path, branch: record.branch) else {
                return (L("não foi possível confirmar se há commits só aqui", "could not confirm whether there are commits only here"), nil)
            }
            guard unsaved == 0 else {
                return (Fmt.count(unsaved, L("commit que só existe aqui", "commit that only exists here"), L("commits que só existem aqui", "commits that only exist here")), nil)
            }
            guard !record.hasSubmodules else { return (WorktreeNotes.submodules, nil) }
        }

        // Without --force git itself refuses a worktree that is not clean.
        let force = allowLoss && (dirty != 0 || record.hasSubmodules)
        let arguments = gitArguments(for: repository) + ["worktree", "remove"] + (force ? ["--force"] : []) + [item.path]
        let output = Git.run(arguments, timeout: 600)
        guard let output, output.ok else { return (gitError(output), nil) }
        return (nil, record.branch.map { L("a branch \($0) continua no repositório", "branch \($0) stays in the repository") })
    }

    /// Drops the records of worktrees whose folder is gone.
    private func dropRecords(_ item: Item) -> String? {
        guard let repository = item.repository else { return L("repositório desconhecido", "unknown repository") }
        let repo = Git.repository(gitDir: gitDirectory(of: repository))
        let records = Git.linkedWorktrees(of: repo)
        var errors: [String] = []
        for target in item.targets {
            // Already dropped by someone else: nothing left to do.
            guard let record = records.first(where: { $0.path == target }) else { continue }
            guard record.isSafelyStale else {
                errors.append(L("a pasta \(Fmt.tilde(target)) voltou a existir ou o registro mudou",
                                 "the folder \(Fmt.tilde(target)) exists again or the record changed"))
                continue
            }
            // With the folder gone, git only deletes its own record.
            let output = Git.run(gitArguments(for: repository) + ["worktree", "remove", target])
            if output?.ok != true { errors.append(gitError(output)) }
        }
        return errors.first
    }

    // MARK: - Folders

    private func removeFolders(_ item: Item) -> String? {
        // Only ever delete what the item kind allows, whatever the item says.
        let allowed: (String) -> Bool
        switch item.kind {
        case .dependencies:
            allowed = { target in
                (target as NSString).lastPathComponent == "node_modules"
                    // The package.json beside it is what makes it possible to install again.
                    && Paths.isRegularFile((target as NSString).deletingLastPathComponent + "/package.json")
            }
        case .cache:
            let known = Set(CacheSpec.named(String(item.id.dropFirst("cache:".count)))?.existingPaths(home: scan.home) ?? [])
            allowed = known.contains
        case .worktree, .staleRecords:
            return L("tipo inesperado", "unexpected kind")
        }

        var errors: [String] = []
        for target in item.targets {
            // Gone since the scan: nothing left to do.
            guard Paths.exists(target) else { continue }
            // A real folder reached without crossing any symbolic link.
            guard target.hasPrefix("/"), Paths.isDirectory(target), Paths.canonical(target) == target, allowed(target) else {
                errors.append(L("caminho recusado: ", "path refused: ") + Fmt.tilde(target))
                continue
            }
            if item.orphansOnly {
                removeOrphans(in: target)
            } else if let error = Self.removeTree(target) {
                errors.append(error)
            }
        }
        return errors.first
    }

    /// Deletes a folder and everything in it. Symbolic links inside it are
    /// deleted as links: what they point to is left alone. Returns an error
    /// message on failure.
    static func removeTree(_ path: String) -> String? {
        do {
            try FileManager.default.removeItem(atPath: path)
            return nil
        } catch {
            // Read-only folders defeat FileManager; `rm` copes with more cases.
            let rm = Process()
            rm.executableURL = URL(fileURLWithPath: "/bin/rm")
            rm.arguments = ["-rf", "--", path]
            rm.standardError = FileHandle.nullDevice
            if (try? rm.run()) != nil { rm.waitUntilExit() }
            return Paths.exists(path) ? L("não foi possível apagar ", "could not delete ") + "\(Fmt.tilde(path)): \(error.localizedDescription)" : nil
        }
    }

    /// Unlinks the store files no project references any more.
    private func removeOrphans(in store: String) {
        let reader = BulkDirReader()
        func visit(_ directory: String) {
            var subdirs: [String] = []
            var orphans: [String] = []
            let holdsContent = StoreLayout.holdsContent(directory, store: store)
            reader.read(directory) { entry in
                if entry.isDirectory {
                    subdirs.append(String(cString: entry.name))
                } else if holdsContent, StoreLayout.isOrphan(entry) {
                    orphans.append(String(cString: entry.name))
                }
            }
            for name in orphans { unlink(directory + "/" + name) }
            for name in subdirs { visit(directory + "/" + name) }
        }
        visit(store)
    }
}
