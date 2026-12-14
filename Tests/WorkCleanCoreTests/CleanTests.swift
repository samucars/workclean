import Foundation
import Testing
@testable import WorkCleanCore

@Suite(.serialized) struct CleanTests {
    // MARK: Folders

    @Test func cleaningNodeModulesDeletesOnlyThemAndNeverFollowsLinks() throws {
        let fixture = try Fixture()
        try fixture.write(fixture.outside + "/precious/work.txt", text: "do not delete\n")
        let project = fixture.work + "/app"
        let modules = try fixture.nodeModules(in: project, bytes: 131_072)
        try fixture.write(project + "/src/main.js", text: "code\n")
        try fixture.symlink(at: modules + "/pkg/link-to-folder", to: fixture.outside + "/precious")
        try fixture.symlink(at: modules + "/.bin/link-to-file", to: fixture.outside + "/precious/work.txt")

        let scan = fixture.scan()
        let item = try #require(scan.dependencies(at: project))
        let report = Cleaner(scan: scan).clean(ids: [item.id])

        #expect(report.outcomes.count == 1)
        #expect(report.outcomes[0].ok)
        #expect(report.outcomes[0].freedBytes == item.reclaimBytes)
        #expect(report.freedBytes == item.reclaimBytes)
        #expect(item.reclaimBytes >= 131_072)
        #expect(report.failures.isEmpty)
        #expect(!fixture.exists(modules))
        #expect(fixture.exists(project + "/package.json"))
        #expect(fixture.exists(project + "/src/main.js"))
        #expect(fixture.read(fixture.outside + "/precious/work.txt") == "do not delete\n")
    }

    @Test func aFolderSwappedForALinkAfterTheScanIsRefused() throws {
        let fixture = try Fixture()
        try fixture.write(fixture.outside + "/precious/work.txt", text: "do not delete\n")
        let project = fixture.work + "/app"
        let modules = try fixture.nodeModules(in: project)
        let moved = fixture.work + "/moved"
        try fixture.nodeModules(in: moved)

        let scan = fixture.scan()
        // The folder itself becomes a link...
        try FileManager.default.removeItem(atPath: modules)
        try fixture.symlink(at: modules, to: fixture.outside + "/precious")
        // ...and so does a folder above another one.
        try FileManager.default.moveItem(atPath: moved, toPath: fixture.outside + "/moved")
        try fixture.symlink(at: moved, to: fixture.outside + "/moved")

        let report = Cleaner(scan: scan).clean(ids: ["deps:" + project, "deps:" + moved])
        #expect(report.outcomes.count == 2)
        #expect(report.outcomes.allSatisfy { !$0.ok && $0.freedBytes == 0 })
        #expect(report.freedBytes == 0)
        #expect(fixture.exists(fixture.outside + "/precious/work.txt"))
        #expect(fixture.exists(fixture.outside + "/moved/node_modules/pkg/index.js"))
    }

    @Test func whatTheScanDidNotProduceIsRefused() throws {
        let fixture = try Fixture()
        let project = fixture.work + "/app"
        try fixture.nodeModules(in: project)
        let scan = fixture.scan()

        // Created after the scan: real, but never scanned.
        let later = fixture.work + "/later"
        try fixture.nodeModules(in: later)

        let report = Cleaner(scan: scan).clean(ids: ["deps:" + later, later + "/node_modules", fixture.outside, "/"])
        #expect(report.outcomes.count == 4)
        #expect(report.outcomes.allSatisfy { !$0.ok && $0.item == nil && $0.freedBytes == 0 })
        #expect(fixture.exists(later + "/node_modules/pkg/index.js"))
        #expect(fixture.exists(project + "/node_modules/pkg/index.js"))
    }

    @Test func anItemPointingAtSomethingElseIsRefused() throws {
        let fixture = try Fixture()
        let project = fixture.work + "/app"
        try fixture.nodeModules(in: project)
        try fixture.write(project + "/src/main.js", text: "code\n")
        try fixture.write(fixture.work + "/bare/node_modules/x/index.js", bytes: 4_096)
        var scan = fixture.scan()

        // Even a scan result gone wrong cannot make the cleaner delete other folders.
        var wrong = Item(id: "deps:wrong", kind: .dependencies, group: "g", title: "t", path: project)
        wrong.targets = [project + "/src", project, fixture.work + "/bare/node_modules", "node_modules"]
        var fakeCache = Item(id: "cache:npm", kind: .cache, group: "g", title: "t", path: project)
        fakeCache.targets = [project + "/node_modules"]
        scan.items += [wrong, fakeCache]

        let report = Cleaner(scan: scan).clean(ids: ["deps:wrong", "cache:npm"])
        #expect(report.outcomes.allSatisfy { !$0.ok })
        #expect(fixture.exists(project + "/src/main.js"))
        #expect(fixture.exists(project + "/node_modules/pkg/index.js"))
        // No package.json beside it, so it is not ours to delete.
        #expect(fixture.exists(fixture.work + "/bare/node_modules/x/index.js"))
    }

    // MARK: Worktrees

    @Test func theMainCheckoutIsNeverRemoved() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let feature = try fixture.worktree(of: repo, named: "feature")
        var scan = fixture.scan()
        let real = try #require(scan.worktree(at: feature))

        // Not in the scan at all.
        var report = Cleaner(scan: scan).clean(ids: ["wt:" + repo])
        #expect(report.outcomes.count == 1 && !report.outcomes[0].ok)

        // In the scan by mistake, dressed up as its own linked worktree.
        var forged = real
        forged.id = "wt:" + repo
        forged.path = repo
        scan.items.append(forged)
        for allowLoss in [false, true] {
            let cleaner = Cleaner(scan: scan)
            cleaner.allowLoss = allowLoss
            report = cleaner.clean(ids: [forged.id])
            #expect(report.outcomes.count == 1 && !report.outcomes[0].ok)
            #expect(report.freedBytes == 0)
        }
        #expect(Paths.isDirectory(repo + "/.git"))
        #expect(fixture.exists(repo + "/README.md"))
        #expect(fixture.exists(feature + "/README.md"))
        #expect(fixture.gitOutput(["status", "--porcelain"], in: repo) == "")
    }

    @Test func aRiskyWorktreeIsLeftAloneWithoutTheExplicitFlag() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let untracked = try fixture.worktree(of: repo, named: "untracked")
        try fixture.write(untracked + "/notes.txt", text: "notes\n")
        let modified = try fixture.worktree(of: repo, named: "modified")
        try fixture.write(modified + "/README.md", text: "edited\n")
        let unpushed = try fixture.worktree(of: repo, named: "unpushed")
        try fixture.commit(in: unpushed)
        let locked = try fixture.worktree(of: repo, named: "locked")
        try fixture.git(["worktree", "lock", locked], in: repo)
        // Safe when scanned, changed before the clean.
        let later = try fixture.worktree(of: repo, named: "later")

        let scan = fixture.scan()
        #expect(scan.safeIDs == ["wt:" + later])
        try fixture.write(later + "/late.txt", text: "written after the scan\n")
        let all = [untracked, modified, unpushed, locked, later]
        let ids = all.map { "wt:" + $0 }

        var report = Cleaner(scan: scan).clean(ids: ids)
        #expect(report.outcomes.count == 5)
        #expect(report.outcomes.allSatisfy { !$0.ok && $0.message != nil })
        #expect(report.freedBytes == 0)
        for path in all { #expect(fixture.exists(path + "/README.md")) }
        #expect(fixture.exists(untracked + "/notes.txt"))
        #expect(fixture.exists(later + "/late.txt"))
        #expect(fixture.read(modified + "/README.md") == "edited\n")
        var listed = try fixture.git(["worktree", "list", "--porcelain"], in: repo)
        for path in all { #expect(listed.contains("worktree " + path + "\n")) }

        // With the flag the risky ones go; the locked one still stays.
        let cleaner = Cleaner(scan: scan)
        cleaner.allowLoss = true
        report = cleaner.clean(ids: ids)
        #expect(report.failures.map(\.id) == ["wt:" + locked])
        for path in [untracked, modified, unpushed, later] { #expect(!fixture.exists(path)) }
        #expect(fixture.exists(locked + "/README.md"))
        listed = try fixture.git(["worktree", "list", "--porcelain"], in: repo)
        #expect(listed.contains("worktree " + locked + "\n"))
        #expect(!listed.contains("worktree " + unpushed + "\n"))
        // The branch and its commit are still in the repository.
        #expect(fixture.gitOutput(["rev-list", "--count", "main..unpushed"], in: repo) == "1\n")
    }

    @Test func aCleanWorktreeIsRemovedAndGitStaysConsistent() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo)
        let feature = try fixture.worktree(of: repo, named: "feature")
        try fixture.nodeModules(in: feature, bytes: 262_144)
        let other = try fixture.worktree(of: repo, named: "other")

        let scan = fixture.scan()
        let item = try #require(scan.worktree(at: feature))
        let child = try #require(scan.dependencies(at: feature))
        #expect(item.risk == .safe)

        // The child is covered by its parent: one outcome, counted once.
        let report = Cleaner(scan: scan).clean(ids: [child.id, item.id])
        #expect(report.outcomes.map(\.id) == [item.id])
        #expect(report.outcomes[0].ok)
        #expect(report.freedBytes == item.reclaimBytes)
        #expect(item.reclaimBytes >= 262_144)

        #expect(!fixture.exists(feature))
        #expect(!fixture.exists(repo + "/.git/worktrees/feature"))
        let listed = try fixture.git(["worktree", "list", "--porcelain"], in: repo)
        #expect(!listed.contains(feature))
        #expect(listed.contains("worktree " + repo + "\n"))
        #expect(listed.contains("worktree " + other + "\n"))
        // Nothing left for git to tidy up, and the repository is intact.
        #expect(fixture.gitOutput(["worktree", "prune", "--dry-run", "--verbose"], in: repo) == "")
        try fixture.git(["fsck", "--no-dangling"], in: repo)
        #expect(fixture.gitOutput(["branch", "--list", "feature"], in: repo).contains("feature"))
        #expect(fixture.gitOutput(["status", "--porcelain"], in: repo) == "")
        #expect(fixture.exists(repo + "/node_modules/pkg/index.js"))
        #expect(fixture.exists(other + "/README.md"))

        // A second scan no longer sees it.
        #expect(fixture.scan().worktree(at: feature) == nil)
    }

    @Test func onlyTheNodeModulesOfAWorktreeCanBeCleaned() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let feature = try fixture.worktree(of: repo, named: "feature")
        try fixture.nodeModules(in: feature)
        // Risky as a worktree, yet its node_modules can still be installed again.
        try fixture.write(feature + "/notes.txt", text: "notes\n")

        let scan = fixture.scan()
        #expect(scan.worktree(at: feature)?.risk == .caution)
        let report = Cleaner(scan: scan).clean(ids: ["wt:" + feature, "deps:" + feature])
        #expect(report.outcomes.map(\.ok) == [false, true])
        #expect(!fixture.exists(feature + "/node_modules"))
        #expect(fixture.exists(feature + "/notes.txt"))
        #expect(fixture.exists(feature + "/package.json"))
    }

    @Test func recordsOfVanishedWorktreesAreDropped() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let gone = try fixture.worktree(of: repo, named: "gone")
        let stays = try fixture.worktree(of: repo, named: "stays")
        try FileManager.default.removeItem(atPath: gone)

        let scan = fixture.scan()
        let stale = try #require(scan.items(.staleRecords).first)
        let report = Cleaner(scan: scan).clean(ids: [stale.id])
        #expect(report.failures.isEmpty)
        let listed = try fixture.git(["worktree", "list", "--porcelain"], in: repo)
        #expect(!listed.contains(gone))
        #expect(listed.contains("worktree " + stays + "\n"))
        #expect(!fixture.exists(repo + "/.git/worktrees/gone"))
        #expect(fixture.gitOutput(["branch", "--list", "gone"], in: repo).contains("gone"))
    }

    // MARK: Caches

    @Test func aCacheIsDeletedAndAStoreOnlyLosesWhatNothingUses() throws {
        let fixture = try Fixture()
        let cache = fixture.home + "/.npm/_cacache"
        try fixture.write(cache + "/content/blob.bin", bytes: 65_536)
        let store = fixture.home + "/Library/pnpm/store"
        try fixture.write(store + "/v10/files/00/orphan", bytes: 32_768)
        try fixture.write(store + "/v10/files/00/used", bytes: 65_536)
        try fixture.write(store + "/v10/files/00/abc-index.json", text: "{}")
        try fixture.write(store + "/v10/index/00/pkg.json", text: "{}")
        let project = fixture.work + "/app"
        try fixture.nodeModules(in: project)
        guard try fixture.clone(store + "/v10/files/00/used", to: project + "/node_modules/pkg/used.js") else { return }

        let scan = fixture.scan(caches: true)
        let storeItem = try #require(scan.item(id: "cache:pnpm-store"))
        let deps = try #require(scan.dependencies(at: project))
        let orphan = fixture.allocated(store + "/v10/files/00/orphan")
        let used = fixture.allocated(store + "/v10/files/00/used")
        let own = fixture.allocated(project + "/node_modules/pkg/index.js")
        #expect(storeItem.orphansOnly)
        #expect(storeItem.reclaimBytes == orphan)
        #expect(storeItem.sharedBytes == used)
        #expect(deps.reclaimBytes == own)
        #expect(scan.reclaimable([storeItem.id, deps.id]) == orphan + own + used)

        // Alone, the store only lets go of the file nothing uses.
        var report = Cleaner(scan: scan).clean(ids: [storeItem.id])
        #expect(report.failures.isEmpty)
        #expect(report.freedBytes == orphan)
        #expect(!fixture.exists(store + "/v10/files/00/orphan"))
        #expect(fixture.exists(store + "/v10/files/00/used"))
        #expect(fixture.exists(store + "/v10/files/00/abc-index.json"))
        #expect(fixture.exists(store + "/v10/index/00/pkg.json"))
        #expect(fixture.exists(project + "/node_modules/pkg/used.js"))

        // Together with the project that used it, the rest goes too.
        let again = fixture.scan(caches: true)
        report = Cleaner(scan: again).clean(ids: again.items.map(\.id))
        #expect(report.failures.isEmpty)
        #expect(report.freedBytes == again.reclaimable(again.items.map(\.id)))
        #expect(!fixture.exists(cache))
        #expect(!fixture.exists(project + "/node_modules"))
        #expect(!fixture.exists(store + "/v10/files/00/used"))
        #expect(fixture.exists(store + "/v10/files/00/abc-index.json"))
        #expect(fixture.exists(fixture.home + "/.npm"))
    }
}
