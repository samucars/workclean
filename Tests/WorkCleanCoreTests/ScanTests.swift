import Foundation
import Testing
@testable import WorkCleanCore

@Suite(.serialized) struct ScanTests {
    // MARK: Sizes

    @Test func hardLinkedFilesAreCountedOnce() throws {
        let fixture = try Fixture()
        let project = fixture.work + "/app"
        let modules = try fixture.nodeModules(in: project)
        try fixture.write(modules + "/pkg/big.bin", bytes: 1_048_576)
        try fixture.hardLink(at: modules + "/other/big-again.bin", to: modules + "/pkg/big.bin")
        // The second link of this one is outside the scan: deleting node_modules frees nothing of it.
        try fixture.write(fixture.outside + "/kept.bin", bytes: 524_288)
        try fixture.hardLink(at: modules + "/pkg/kept-link.bin", to: fixture.outside + "/kept.bin")

        let scan = fixture.scan()
        let item = try #require(scan.dependencies(at: project))
        let index = fixture.allocated(modules + "/pkg/index.js")
        let big = fixture.allocated(modules + "/pkg/big.bin")
        let kept = fixture.allocated(fixture.outside + "/kept.bin")
        #expect(big >= 1_048_576)
        #expect(item.reclaimBytes == index + big)
        #expect(scan.reclaimable([item.id]) == index + big)
        #expect(item.apparentBytes == index + 2 * big + kept)
        #expect(item.kind == .dependencies)
        #expect(item.lastActivity != nil)
    }

    @Test func dataSharedByTwoItemsIsFreedOnlyWhenBothGo() throws {
        let fixture = try Fixture()
        let first = fixture.work + "/first", second = fixture.work + "/second"
        try fixture.nodeModules(in: first)
        try fixture.nodeModules(in: second, bytes: 32_768)
        try fixture.write(first + "/node_modules/pkg/shared.bin", bytes: 262_144)
        try fixture.hardLink(at: second + "/node_modules/pkg/shared.bin", to: first + "/node_modules/pkg/shared.bin")

        let scan = fixture.scan()
        let a = try #require(scan.dependencies(at: first))
        let b = try #require(scan.dependencies(at: second))
        let ownA = fixture.allocated(first + "/node_modules/pkg/index.js")
        let ownB = fixture.allocated(second + "/node_modules/pkg/index.js")
        let shared = fixture.allocated(first + "/node_modules/pkg/shared.bin")
        #expect(a.reclaimBytes == ownA)
        #expect(b.reclaimBytes == ownB)
        #expect(a.sharedBytes == shared)
        #expect(b.sharedBytes == shared)
        #expect(scan.reclaimable([a.id, b.id]) == ownA + ownB + shared)
    }

    @Test func clonedFilesAreNotCountedTwice() throws {
        let fixture = try Fixture()
        let first = fixture.work + "/first", second = fixture.work + "/second"
        try fixture.nodeModules(in: first)
        try fixture.nodeModules(in: second)
        try fixture.write(first + "/node_modules/pkg/lib.bin", bytes: 262_144)
        guard try fixture.clone(first + "/node_modules/pkg/lib.bin", to: second + "/node_modules/pkg/lib.bin") else {
            return // The temporary volume cannot clone files: nothing to check.
        }
        // A clone whose twin lives outside the scan frees nothing.
        try fixture.write(fixture.outside + "/store.bin", bytes: 131_072)
        let cloned = try fixture.clone(fixture.outside + "/store.bin", to: first + "/node_modules/pkg/from-store.bin")
        #expect(cloned)

        let scan = fixture.scan()
        let a = try #require(scan.dependencies(at: first))
        let b = try #require(scan.dependencies(at: second))
        let own = fixture.allocated(first + "/node_modules/pkg/index.js")
        let lib = fixture.allocated(first + "/node_modules/pkg/lib.bin")
        #expect(a.reclaimBytes == own)
        #expect(b.reclaimBytes == own)
        #expect(scan.reclaimable([a.id, b.id]) == 2 * own + lib)
    }

    // MARK: Symbolic links

    @Test func symbolicLinksAreNotFollowed() throws {
        let fixture = try Fixture()
        try fixture.write(fixture.outside + "/big/huge.bin", bytes: 2_097_152)
        try fixture.nodeModules(in: fixture.outside + "/realproject", bytes: 1_048_576)

        let project = fixture.work + "/app"
        let modules = try fixture.nodeModules(in: project)
        try fixture.symlink(at: modules + "/pkg/link-to-folder", to: fixture.outside + "/big")
        try fixture.symlink(at: modules + "/pkg/link-to-file", to: fixture.outside + "/big/huge.bin")
        // A project reached through a link, and a node_modules that is itself a link.
        try fixture.symlink(at: fixture.work + "/linked-project", to: fixture.outside + "/realproject")
        try fixture.write(fixture.work + "/via-link/package.json", text: "{}")
        try fixture.symlink(at: fixture.work + "/via-link/node_modules", to: fixture.outside + "/realproject/node_modules")

        let scan = fixture.scan()
        #expect(scan.items.map(\.id) == ["deps:" + project])
        let item = try #require(scan.dependencies(at: project))
        #expect(item.targets == [modules])
        #expect(item.reclaimBytes < 100_000)
        #expect(item.apparentBytes < 100_000)
    }

    // MARK: node_modules

    @Test func nodeModulesAreReportedOnceAndNotSearchedInside() throws {
        let fixture = try Fixture()
        let project = fixture.work + "/app"
        let modules = try fixture.nodeModules(in: project)
        // A package with its own node_modules: part of the outer one, not a finding.
        try fixture.write(modules + "/pkg/package.json", text: "{}")
        try fixture.write(modules + "/pkg/node_modules/inner/package.json", text: "{}")
        try fixture.write(modules + "/pkg/node_modules/inner/index.js", bytes: 8_192)
        // A workspace package has dependencies of its own.
        try fixture.nodeModules(in: project + "/packages/a")
        // No package.json beside it: nothing says how to install it again.
        try fixture.write(project + "/tools/node_modules/foo/package.json", text: "{}")
        try fixture.write(project + "/tools/node_modules/foo/node_modules/bar/index.js", bytes: 8_192)
        // Dependencies shipped inside an application belong to the application.
        try fixture.nodeModules(in: project + "/Tool.app/Contents/Resources/app")
        // A folder that only has node_modules is not a project.
        try fixture.write(fixture.work + "/stray/node_modules/foo/index.js", bytes: 8_192)

        let scan = fixture.scan()
        #expect(scan.items.count == 1)
        let item = try #require(scan.dependencies(at: project))
        #expect(item.targets == [modules, project + "/packages/a/node_modules"])
        let expected = [modules + "/pkg/index.js", modules + "/pkg/package.json",
                        modules + "/pkg/node_modules/inner/package.json", modules + "/pkg/node_modules/inner/index.js",
                        project + "/packages/a/node_modules/pkg/index.js"].map(fixture.allocated).reduce(0, +)
        #expect(item.reclaimBytes == expected)
    }

    // MARK: Worktrees

    @Test func linkedWorktreesAreFoundAndTheMainCheckoutIsNot() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo)
        let feature = try fixture.worktree(of: repo, named: "feature")
        try fixture.nodeModules(in: feature, bytes: 65_536)
        try fixture.write(feature + "/build/out.bin", bytes: 32_768)
        try fixture.git(["add", "build"], in: feature)
        try fixture.git(["commit", "-m", "build"], in: feature)
        try fixture.git(["push", "origin", "feature"], in: feature)

        let scan = fixture.scan()
        #expect(scan.items(.worktree).map(\.path) == [feature])
        #expect(scan.worktree(at: repo) == nil)

        let item = try #require(scan.worktree(at: feature))
        #expect(item.repository == repo)
        #expect(item.worktree?.branch == "feature")
        #expect(item.worktree?.name == "feature")
        #expect(item.risk == .safe)
        #expect(!item.isRisky)
        #expect(item.lastActivity != nil)

        let child = try #require(scan.dependencies(at: feature))
        #expect(child.parentID == item.id)
        #expect(child.targets == [feature + "/node_modules"])
        #expect(child.reclaimBytes == fixture.allocated(feature + "/node_modules/pkg/index.js"))
        #expect(item.reclaimBytes >= child.reclaimBytes + fixture.allocated(feature + "/build/out.bin"))
        #expect(scan.reclaimable([item.id, child.id]) == item.reclaimBytes)

        let main = try #require(scan.dependencies(at: repo))
        #expect(main.parentID == nil)
        #expect(main.targets == [repo + "/node_modules"])
    }

    @Test func aWorktreeBelongsToTheScanOfItsRepositoryWhereverItIs() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo)
        let far = try fixture.worktree(of: repo, named: "far", at: fixture.outside)

        // Scanning the repository lists its worktree even though it lives elsewhere.
        #expect(fixture.scan().worktree(at: far) != nil)

        // Scanning only the worktree's folder lists it, and nothing of the repository outside that folder.
        let narrow = fixture.scan(roots: [fixture.outside])
        #expect(narrow.items.map(\.id) == ["wt:" + far])
    }

    @Test func everyRiskyStateIsReported() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")

        let clean = try fixture.worktree(of: repo, named: "clean")
        let modified = try fixture.worktree(of: repo, named: "modified")
        try fixture.write(modified + "/README.md", text: "edited\n")
        let staged = try fixture.worktree(of: repo, named: "staged")
        try fixture.write(staged + "/new.txt", text: "new\n")
        try fixture.git(["add", "new.txt"], in: staged)
        let untracked = try fixture.worktree(of: repo, named: "untracked")
        try fixture.write(untracked + "/notes.txt", text: "notes\n")
        let unpushed = try fixture.worktree(of: repo, named: "unpushed")
        try fixture.commit(in: unpushed)
        let pushed = try fixture.worktree(of: repo, named: "pushed")
        try fixture.commit(in: pushed)
        try fixture.git(["push", "origin", "pushed"], in: pushed)
        let kept = try fixture.worktree(of: repo, named: "kept")
        try fixture.commit(in: kept)
        try fixture.git(["branch", "backup", "kept"], in: repo)
        let detached = try fixture.worktree(of: repo, named: "detached", detached: true)
        try fixture.commit(in: detached)
        let detachedAtMain = try fixture.worktree(of: repo, named: "detached-at-main", detached: true)
        let locked = try fixture.worktree(of: repo, named: "locked")
        try fixture.git(["worktree", "lock", locked], in: repo)

        let scan = fixture.scan(staleDays: 0)
        func state(_ path: String) throws -> (Item, WorktreeState) {
            let item = try #require(scan.worktree(at: path))
            return (item, try #require(item.worktree))
        }

        var (item, worktree) = try state(clean)
        #expect(item.risk == .safe)
        #expect(worktree.changedFiles == 0 && worktree.untrackedFiles == 0 && worktree.unsavedCommits == 0 && !worktree.locked)

        (item, worktree) = try state(modified)
        #expect(item.risk == .caution)
        #expect(worktree.changedFiles == 1 && worktree.untrackedFiles == 0)

        (item, worktree) = try state(staged)
        #expect(item.risk == .caution)
        #expect(worktree.changedFiles == 1 && worktree.untrackedFiles == 0)

        (item, worktree) = try state(untracked)
        #expect(item.risk == .caution)
        #expect(worktree.changedFiles == 0 && worktree.untrackedFiles == 1)

        (item, worktree) = try state(unpushed)
        #expect(item.risk == .caution)
        #expect(worktree.unsavedCommits == 1 && worktree.changedFiles == 0 && worktree.untrackedFiles == 0)

        (item, worktree) = try state(pushed)
        #expect(item.risk == .safe)
        #expect(worktree.unsavedCommits == 0)

        (item, worktree) = try state(kept)
        #expect(item.risk == .safe)
        #expect(worktree.unsavedCommits == 0)

        (item, worktree) = try state(detached)
        #expect(item.risk == .caution)
        #expect(worktree.branch == nil && worktree.unsavedCommits == 1)

        (item, worktree) = try state(detachedAtMain)
        #expect(item.risk == .safe)
        #expect(worktree.branch == nil && worktree.unsavedCommits == 0)

        (item, worktree) = try state(locked)
        #expect(item.risk == .blocked)
        #expect(worktree.locked)

        // Nothing risky is ever offered by default.
        let safe = Set(["clean", "pushed", "kept", "detached-at-main"].map { "wt:" + fixture.work + "/" + $0 })
        #expect(Set(scan.safeIDs) == safe)
        #expect(Set(scan.suggestedIDs) == safe)
        #expect(scan.items.filter(\.isRisky).count == 6)
        for risky in scan.items where risky.isRisky {
            #expect(!risky.suggested)
            #expect(!risky.notes.isEmpty)
        }
    }

    @Test func recentWorkIsNotSuggested() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        _ = try fixture.worktree(of: repo, named: "fresh")
        let scan = fixture.scan(staleDays: 14)
        #expect(scan.safeIDs.count == 1)
        #expect(scan.suggestedIDs.isEmpty)
    }

    @Test func recordsOfVanishedWorktreesAreListedOnlyWhenNothingIsLost() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let gone = try fixture.worktree(of: repo, named: "gone")
        let goneDetached = try fixture.worktree(of: repo, named: "gone-detached", detached: true)
        try FileManager.default.removeItem(atPath: gone)
        try FileManager.default.removeItem(atPath: goneDetached)

        let scan = fixture.scan()
        #expect(scan.items(.worktree).isEmpty)
        let stale = try #require(scan.items(.staleRecords).first)
        // The detached record may be the only thing holding its commits.
        #expect(stale.targets == [gone])
        #expect(stale.repository == repo)
    }

    @Test func aFolderReusedBySomethingElseIsNotTakenForTheWorktree() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let reused = try fixture.worktree(of: repo, named: "reused")
        try FileManager.default.removeItem(atPath: reused)
        // Another repository now lives where the worktree used to be.
        try fixture.makeDirectory(reused)
        try fixture.git(["init", "-b", "main"], in: reused)
        try fixture.write(reused + "/work.txt", text: "someone's work\n")

        let scan = fixture.scan()
        #expect(scan.items(.worktree).isEmpty)
        #expect(scan.items(.staleRecords).isEmpty)
    }

    // MARK: Read-only

    @Test func aScanLeavesEveryFileUntouched() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo)
        let clean = try fixture.worktree(of: repo, named: "clean")
        try fixture.nodeModules(in: clean)
        let modified = try fixture.worktree(of: repo, named: "modified")
        try fixture.write(modified + "/README.md", text: "edited\n")
        let untracked = try fixture.worktree(of: repo, named: "untracked")
        try fixture.write(untracked + "/notes.txt", text: "notes\n")
        try fixture.nodeModules(in: fixture.work + "/plain")
        // Settings that make `git status` want to write: a file system
        // monitor to start, a cache of untracked files to store.
        try fixture.git(["config", "core.fsmonitor", "true"], in: repo)
        try fixture.git(["config", "core.untrackedCache", "true"], in: repo)
        // Everything looks old, so every entry of every index is out of date
        // and git would like to refresh and rewrite them.
        try fixture.age(repository: repo, days: 60)
        for path in [clean, modified, untracked] { try fixture.age(worktree: path, of: repo, days: 60) }
        try fixture.age(fixture.root, days: 60)

        let before = fixture.snapshot()
        let first = fixture.scan()
        let second = fixture.scan()
        let after = fixture.snapshot()

        #expect(before.count > 100)
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        #expect(changed.isEmpty, "changed by the scan: \(changed.prefix(10))")

        // What was idle before the scans is still idle after them.
        #expect(first.suggestedIDs.sorted() == ["deps:" + clean, "deps:" + fixture.work + "/plain", "deps:" + repo, "wt:" + clean].sorted())
        #expect(second.suggestedIDs == first.suggestedIDs)
        #expect(second.items.map(\.lastActivity) == first.items.map(\.lastActivity))
        #expect(second.items.map(\.risk) == first.items.map(\.risk))
    }

    @Test func gitHousekeepingDoesNotMakeAnythingLookUsed() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo)
        let idle = try fixture.worktree(of: repo, named: "idle")
        try fixture.age(worktree: idle, of: repo, days: 60)
        try fixture.age(repository: repo, days: 60)

        let before = fixture.scan()
        let worktree = try #require(before.worktree(at: idle))
        let main = try #require(before.dependencies(at: repo))
        #expect(worktree.suggested && main.suggested)
        let activity = try #require(worktree.lastActivity)
        #expect(Date().timeIntervalSince(activity) > 59 * 86_400)

        // What git does on its own after a commit or a fetch somewhere in the
        // repository: pack, and rewrite the reflog of every worktree.
        try fixture.git(["gc", "--quiet"], in: repo)
        try fixture.git(["reflog", "expire", "--all", "--expire=never"], in: repo)
        try fixture.git(["fetch", "--quiet", "origin"], in: repo)
        let rewritten = Paths.modified(repo + "/.git/worktrees/idle/logs/HEAD")
        #expect(Date().timeIntervalSince1970 - Double(rewritten) < 300, "git did not rewrite the reflog: the test proves nothing")
        #expect(Date().timeIntervalSince1970 - Double(Paths.modified(repo + "/.git")) < 300)

        let after = fixture.scan()
        #expect(after.worktree(at: idle)?.lastActivity == worktree.lastActivity)
        #expect(after.dependencies(at: repo)?.lastActivity == main.lastActivity)
        #expect(after.suggestedIDs.sorted() == before.suggestedIDs.sorted())

        // Real use still counts: a commit in the worktree makes it recent again.
        try fixture.commit(in: idle)
        try fixture.git(["push", "--quiet", "origin", "idle"], in: idle)
        let used = try #require(fixture.scan().worktree(at: idle))
        #expect(!used.suggested)
        #expect(used.risk == .safe)
    }

    // MARK: Caches

    @Test func cachesAreFoundInTheHomeFolderButNotThroughLinks() throws {
        let fixture = try Fixture()
        try fixture.write(fixture.home + "/.npm/_cacache/content/blob.bin", bytes: 65_536)
        try fixture.write(fixture.outside + "/elsewhere/precious.bin", bytes: 65_536)
        try fixture.symlink(at: fixture.home + "/.cache/uv", to: fixture.outside + "/elsewhere")

        let scan = fixture.scan(caches: true)
        #expect(scan.items.map(\.id) == ["cache:npm"])
        let npm = try #require(scan.item(id: "cache:npm"))
        #expect(npm.kind == .cache)
        #expect(npm.targets == [fixture.home + "/.npm/_cacache"])
        #expect(npm.reclaimBytes == fixture.allocated(fixture.home + "/.npm/_cacache/content/blob.bin"))
        #expect(fixture.scan(caches: false).items.isEmpty)
    }

    @Test func aCacheIsSuggestedOnlyOnceIdle() throws {
        let fixture = try Fixture()
        let npm = fixture.home + "/.npm/_cacache"
        let browsers = fixture.home + "/Library/Caches/ms-playwright"
        try fixture.write(npm + "/content/blob.bin", bytes: 65_536)
        try fixture.write(browsers + "/chromium/chrome.bin", bytes: 65_536)

        // Written to just now: in use.
        var scan = fixture.scan(caches: true)
        #expect(scan.items.count == 2)
        #expect(scan.suggestedIDs.isEmpty)
        #expect(scan.safeIDs.count == 2)

        try fixture.age(npm, days: 60)
        try fixture.age(browsers, days: 60)
        scan = fixture.scan(caches: true)
        // Idle now; the browsers need a manual reinstall, so they are never suggested.
        #expect(scan.suggestedIDs == ["cache:npm"])
        #expect(scan.item(id: "cache:playwright")?.lastActivity != nil)
    }

    // MARK: Control

    @Test func aScanCanBeCancelled() throws {
        let fixture = try Fixture()
        for index in 0..<6 { try fixture.nodeModules(in: fixture.work + "/project-\(index)") }
        var config = Config()
        config.roots = [fixture.work]
        config.caches = false
        config.minBytes = 0
        let scanner = Scanner(config: config, threads: 2)
        scanner.home = fixture.home
        scanner.progress = { _ in scanner.cancel() }
        let cancelled = scanner.scan()
        #expect(cancelled.cancelled)
        #expect(cancelled.items.isEmpty)

        // The same scanner can be used again.
        scanner.progress = nil
        let complete = scanner.scan()
        #expect(!complete.cancelled)
        #expect(complete.items.count == 6)
    }

    @Test func anAsyncScanStopsWhenItsTaskIsCancelled() async throws {
        let fixture = try Fixture()
        for index in 0..<4 { try fixture.nodeModules(in: fixture.work + "/project-\(index)") }
        var config = Config()
        config.roots = [fixture.work]
        config.caches = false
        config.minBytes = 0
        let scanner = Scanner(config: config, threads: 2)
        scanner.home = fixture.home
        // The scan cannot get past its first report before the task is cancelled.
        let gate = DispatchSemaphore(value: 0)
        scanner.progress = { _ in gate.wait(); gate.signal() }
        let task = Task { await scanner.scanInBackground() }
        task.cancel()
        gate.signal()
        let cancelled = await task.value
        #expect(cancelled.cancelled)
        #expect(cancelled.items.isEmpty)

        scanner.progress = nil
        let complete = await scanner.scanInBackground()
        #expect(!complete.cancelled)
        #expect(complete.items.count == 4)
    }

    @Test func progressReachesTheTotal() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo)
        _ = try fixture.worktree(of: repo, named: "feature")
        var config = Config()
        config.roots = [fixture.work]
        config.caches = false
        let scanner = Scanner(config: config, threads: 2)
        scanner.home = fixture.home
        let seen = Recorder()
        scanner.progress = { seen.add($0) }
        _ = scanner.scan()
        let reports = seen.values
        #expect(!reports.isEmpty)
        #expect(reports.map(\.done).max() == reports.first?.total)
    }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ScanProgress] = []
    func add(_ value: ScanProgress) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [ScanProgress] { lock.lock(); defer { lock.unlock() }; return stored }
}
