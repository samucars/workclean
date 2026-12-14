import Foundation
import Testing
@testable import WorkCleanCore

/// Runs the built `workclean` binary against fixtures, the way a user would.
@Suite(.serialized) struct CommandLineTests {
    struct Run {
        var status: Int32
        var output: String
        var errors: String
    }

    /// The binary SwiftPM built next to the tests.
    static let binary: String = {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return package.appendingPathComponent(".build/debug/workclean").path
    }()

    /// Runs the tool without a terminal and with the fixture as home folder,
    /// in Portuguese unless `language` says otherwise. Small findings are
    /// listed too (the fixtures are tiny) unless the arguments say otherwise.
    /// A status of -1 means it could not be started.
    func run(_ arguments: [String], in fixture: Fixture, language: String = "pt") -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.binary)
        process.arguments = (arguments.contains(fixture.work) ? ["--min-size", "0"] : []) + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = fixture.home
        environment["CFFIXED_USER_HOME"] = fixture.home
        environment["WORKCLEAN_LANG"] = language
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: fixture.root)
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return Run(status: -1, output: "", errors: "\(error)") }
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return Run(status: process.terminationStatus, output: output, errors: errors)
    }

    struct Listing: Decodable {
        struct Entry: Decodable {
            var id: String
            var kind: String
            var path: String
            var reclaimBytes: Int64
            var risky: Bool
            var selected: Bool
            var suggested: Bool
        }
        struct Outcome: Decodable {
            var id: String
            var ok: Bool
            var freedBytes: Int64
        }
        var command: String
        var items: [Entry]
        var totalBytes: Int64
        var riskyBytes: Int64
        var moreWithAllBytes: Int64
        var dryRun: Bool?
        var outcomes: [Outcome]?
        var freedBytes: Int64?
    }

    func decode(_ run: Run) throws -> Listing {
        try JSONDecoder().decode(Listing.self, from: Data(run.output.utf8))
    }

    /// A repository with node_modules, one clean worktree and one with unsaved work.
    func populated() throws -> (fixture: Fixture, repo: String, safe: String, risky: String) {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        try fixture.nodeModules(in: repo, bytes: 131_072)
        let safe = try fixture.worktree(of: repo, named: "done")
        let risky = try fixture.worktree(of: repo, named: "wip")
        try fixture.write(risky + "/notes.txt", text: "unsaved\n")
        return (fixture, repo, safe, risky)
    }

    @Test func helpAndVersion() throws {
        let fixture = try Fixture()
        let help = run(["--help"], in: fixture)
        #expect(help.status == 0)
        #expect(help.output.contains("USO") && help.output.contains("--include-risky"))
        let version = run(["--version"], in: fixture)
        #expect(version.status == 0)
        #expect(version.output == "workclean \(WorkClean.version)\n")
    }

    @Test func speaksEnglishWhenAsked() throws {
        let (fixture, _, _, _) = try populated()
        let help = run(["--help"], in: fixture, language: "en")
        #expect(help.output.contains("USAGE") && !help.output.contains("USO"))
        let scan = run(["scan", fixture.work], in: fixture, language: "en")
        #expect(scan.status == 0)
        #expect(scan.output.contains("Worktrees (2 items)"))
        #expect(scan.output.contains("Total reclaimable:"))
        #expect(scan.output.contains("1 untracked file"))
        let plan = run(["clean", fixture.work, "--all", "--dry-run"], in: fixture, language: "en")
        #expect(plan.output.contains("Simulation (--dry-run)"))
        #expect(plan.output.contains("with --include-risky: "))
        let mistake = run(["--nope"], in: fixture, language: "en")
        #expect(mistake.errors.contains("unknown option: --nope"))
    }

    @Test func mistakesExitWithTwo() throws {
        let fixture = try Fixture()
        #expect(run(["--nope"], in: fixture).status == 2)
        #expect(run(["scan", fixture.root + "/missing"], in: fixture).status == 2)
        #expect(run(["scan", "--min-size", "huge"], in: fixture).status == 2)
        let json = run(["clean", fixture.work, "--json"], in: fixture)
        #expect(json.status == 2)
        #expect(json.output.isEmpty)
    }

    @Test func scanListsFindingsAndChangesNothing() throws {
        let (fixture, repo, safe, risky) = try populated()
        let text = run(["scan", fixture.work], in: fixture)
        #expect(text.status == 0)
        #expect(text.output.contains("Worktrees (2 itens)"))
        #expect(text.output.contains("node_modules (1 item)"))
        #expect(text.output.contains("Total recuperável:"))
        #expect(text.output.contains("1 arquivo não rastreado"))

        let listing = try decode(run([fixture.work, "--json"], in: fixture))
        #expect(listing.command == "scan")
        #expect(Set(listing.items.map(\.id)) == ["deps:" + repo, "wt:" + safe, "wt:" + risky])
        #expect(listing.items.first { $0.id == "wt:" + risky }?.risky == true)
        #expect(listing.items.first { $0.id == "wt:" + risky }?.selected == false)
        #expect(listing.items.first { $0.id == "deps:" + repo }?.kind == "node_modules")
        // Everything here was touched just now, so clean takes none of it without --all.
        #expect(listing.items.filter(\.selected).isEmpty)
        #expect(listing.totalBytes == 0)
        #expect(listing.moreWithAllBytes >= 131_072)
        let everything = try decode(run([fixture.work, "--json", "--all"], in: fixture))
        #expect(Set(everything.items.filter(\.selected).map(\.id)) == ["deps:" + repo, "wt:" + safe])
        #expect(everything.totalBytes >= 131_072 && everything.riskyBytes > 0)

        let filtered = try decode(run([fixture.work, "--json", "--only", "worktrees"], in: fixture))
        #expect(filtered.items.allSatisfy { $0.kind == "worktree" } && filtered.items.count == 2)
        let big = try decode(run([fixture.work, "--json", "--min-size", "1GB"], in: fixture))
        let old = try decode(run([fixture.work, "--json", "--older-than", "30d"], in: fixture))
        let any = try decode(run([fixture.work, "--json", "--older-than", "0d"], in: fixture))
        #expect(big.items.isEmpty && old.items.isEmpty && any.items.count == 3)

        #expect(fixture.exists(repo + "/node_modules") && fixture.exists(safe) && fixture.exists(risky))
    }

    @Test func cleanRefusesWithoutATerminalOrYes() throws {
        let (fixture, repo, safe, risky) = try populated()
        let refused = run(["clean", fixture.work], in: fixture)
        #expect(refused.status == 3)
        #expect(refused.errors.contains("--yes"))
        #expect(fixture.exists(repo + "/node_modules") && fixture.exists(safe) && fixture.exists(risky))
    }

    @Test func dryRunDeletesNothing() throws {
        let (fixture, repo, safe, risky) = try populated()
        let text = run(["clean", fixture.work, "--all", "--dry-run"], in: fixture)
        #expect(text.status == 0)
        #expect(text.output.contains("Simulação"))
        #expect(text.output.contains("com --include-risky: mais"))
        #expect(text.output.contains("1 worktree arriscada"))
        // The worktree in the plan takes its ignored files with it: say so.
        #expect(text.output.contains("Atenção: remover uma worktree apaga também os arquivos que o git ignora"))
        #expect(text.output.contains(".env"))

        let listing = try decode(run(["clean", fixture.work, "--dry-run", "--yes", "--all", "--include-risky", "--json"], in: fixture))
        #expect(listing.dryRun == true)
        #expect(listing.outcomes?.count == nil)
        #expect(listing.items.filter { !$0.selected }.isEmpty)
        #expect(fixture.exists(repo + "/node_modules") && fixture.exists(safe) && fixture.exists(risky + "/notes.txt"))
    }

    @Test func cleanTakesOnlyIdleItemsByDefault() throws {
        let fixture = try Fixture()
        let old = fixture.work + "/old", fresh = fixture.work + "/fresh"
        try fixture.nodeModules(in: old, bytes: 131_072)
        try fixture.nodeModules(in: fresh, bytes: 65_536)
        try fixture.age(old, days: 60)

        // The scan lists both and marks the one clean would take.
        let listing = try decode(run([fixture.work, "--json"], in: fixture))
        #expect(listing.items.count == 2)
        #expect(listing.items.filter(\.selected).map(\.id) == ["deps:" + old])
        #expect(listing.items.filter(\.suggested).map(\.id) == ["deps:" + old])
        #expect(listing.totalBytes == fixture.allocated(old + "/node_modules/pkg/index.js"))
        #expect(listing.moreWithAllBytes == fixture.allocated(fresh + "/node_modules/pkg/index.js"))
        let scan = run(["scan", fixture.work], in: fixture)
        #expect(scan.output.contains("o que `workclean clean` apaga por padrão"))
        #expect(scan.output.components(separatedBy: "\n").filter { $0.hasPrefix("* ") }.count == 1)

        // The plan says what is left out and how to get it.
        let plan = run(["clean", fixture.work, "--dry-run"], in: fixture)
        #expect(plan.output.contains("old/node_modules"))
        #expect(!plan.output.contains("fresh/node_modules"))
        #expect(plan.output.contains("Seria liberado: "))
        #expect(plan.output.contains("com --all: mais"))
        #expect(plan.output.contains("1 item seguro"))
        // No worktree in the plan, so no warning about ignored files.
        #expect(!plan.output.contains("Atenção"))

        let cleaned = run(["clean", fixture.work, "--yes"], in: fixture)
        #expect(cleaned.status == 0)
        #expect(!fixture.exists(old + "/node_modules"))
        #expect(fixture.exists(fresh + "/node_modules/pkg/index.js"))

        let nothing = run(["clean", fixture.work, "--yes"], in: fixture)
        #expect(nothing.status == 0)
        #expect(nothing.output.contains("Nada a limpar com estas opções."))
        #expect(nothing.output.contains("com --all: mais"))
        #expect(fixture.exists(fresh + "/node_modules/pkg/index.js"))

        // An explicit age replaces the default one; no age at all means everything.
        let month = try decode(run(["clean", fixture.work, "--dry-run", "--json", "--older-than", "30d"], in: fixture))
        #expect(month.items.isEmpty)
        let all = try decode(run(["clean", fixture.work, "--dry-run", "--json", "--all"], in: fixture))
        let zero = try decode(run(["clean", fixture.work, "--dry-run", "--json", "--older-than", "0d"], in: fixture))
        #expect(all.items.filter(\.selected).map(\.id) == ["deps:" + fresh])
        #expect(zero.items.filter(\.selected).map(\.id) == ["deps:" + fresh])
        #expect(all.moreWithAllBytes == 0)
        #expect(run(["clean", fixture.work, "--yes", "--older-than", "0d"], in: fixture).status == 0)
        #expect(!fixture.exists(fresh + "/node_modules"))
    }

    @Test func riskyWorktreesNeedTheirFlagAndTheSameAge() throws {
        let fixture = try Fixture()
        let repo = try fixture.repository("app")
        let oldDone = try fixture.worktree(of: repo, named: "old-done")
        let newDone = try fixture.worktree(of: repo, named: "new-done")
        let oldWip = try fixture.worktree(of: repo, named: "old-wip")
        let newWip = try fixture.worktree(of: repo, named: "new-wip")
        let locked = try fixture.worktree(of: repo, named: "old-locked")
        try fixture.write(oldWip + "/notes.txt", text: "unsaved\n")
        try fixture.write(newWip + "/notes.txt", text: "unsaved\n")
        try fixture.git(["worktree", "lock", locked], in: repo)
        for path in [oldDone, oldWip, locked] { try fixture.age(worktree: path, of: repo, days: 60) }
        func remaining() -> [String] {
            [oldDone, newDone, oldWip, newWip, locked].filter(fixture.exists).map { ($0 as NSString).lastPathComponent }
        }

        let plan = run(["clean", fixture.work, "--dry-run"], in: fixture)
        #expect(plan.output.contains("Seria liberado: "))
        #expect(plan.output.contains("1 item\n"))
        #expect(plan.output.contains("Atenção: remover uma worktree"))
        #expect(plan.output.contains("com --all: mais"))
        #expect(plan.output.contains("com --include-risky: mais"))
        #expect(plan.output.contains("1 worktree trancada nunca é removida"))
        #expect(remaining().count == 5)

        #expect(run(["clean", fixture.work, "--yes"], in: fixture).status == 0)
        #expect(remaining() == ["new-done", "old-wip", "new-wip", "old-locked"])
        #expect(run(["clean", fixture.work, "--yes", "--include-risky"], in: fixture).status == 0)
        #expect(remaining() == ["new-done", "new-wip", "old-locked"])
        #expect(run(["clean", fixture.work, "--yes", "--all"], in: fixture).status == 0)
        #expect(remaining() == ["new-wip", "old-locked"])
        #expect(run(["clean", fixture.work, "--yes", "--all", "--include-risky"], in: fixture).status == 0)
        #expect(remaining() == ["old-locked"])
        #expect(fixture.exists(repo + "/README.md"))
    }

    @Test func cleanDeletesWhatIsSafeAndLeavesRiskyWorktrees() throws {
        let (fixture, repo, safe, risky) = try populated()

        let onlyDeps = run(["clean", fixture.work, "--yes", "--all", "--only", "node_modules"], in: fixture)
        #expect(onlyDeps.status == 0)
        #expect(onlyDeps.output.contains("Liberado:"))
        #expect(!fixture.exists(repo + "/node_modules"))
        #expect(fixture.exists(safe) && fixture.exists(risky))

        let rest = try decode(run(["clean", fixture.work, "--yes", "--all", "--json"], in: fixture))
        #expect(rest.outcomes?.map(\.id) == ["wt:" + safe])
        #expect(rest.outcomes?.filter { !$0.ok }.isEmpty == true)
        #expect(!fixture.exists(safe))
        #expect(fixture.exists(risky + "/notes.txt"))

        let nothing = run(["clean", fixture.work, "--yes", "--all"], in: fixture)
        #expect(nothing.status == 0)
        #expect(nothing.output.contains("Nada a limpar com estas opções."))
        #expect(nothing.output.contains("com --include-risky: mais"))
        #expect(fixture.exists(risky + "/notes.txt"))

        let forced = run(["clean", fixture.work, "--yes", "--all", "--include-risky"], in: fixture)
        #expect(forced.status == 0)
        #expect(!fixture.exists(risky))
        #expect(fixture.gitOutput(["worktree", "list", "--porcelain"], in: repo).components(separatedBy: "worktree ").count == 2)
        #expect(fixture.exists(repo + "/README.md"))
    }

    @Test func aFailedItemExitsWithOne() throws {
        let fixture = try Fixture()
        let project = fixture.work + "/app"
        try fixture.nodeModules(in: project)
        // A folder that cannot be emptied makes the deletion fail.
        try fixture.write(project + "/node_modules/pkg/sealed/file.txt", text: "x")
        chmod(project + "/node_modules/pkg/sealed", 0o555)
        defer { chmod(project + "/node_modules/pkg/sealed", 0o755) }
        let failed = run(["clean", fixture.work, "--yes", "--all"], in: fixture)
        #expect(failed.status == 1)
        #expect(failed.output.contains("FALHOU"))
    }
}
