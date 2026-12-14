import Foundation
import Testing
@testable import WorkCleanCore
@testable import workclean

@Suite struct FormatTests {
    @Test func bytesUseDecimalUnits() {
        func bytes(_ value: Int64) -> String { Fmt.bytes(value, in: .portuguese) }
        #expect(bytes(0) == "0 B")
        #expect(bytes(512) == "512 B")
        #expect(bytes(12_400) == "12 KB")
        #expect(bytes(3_400_000) == "3,4 MB")
        #expect(bytes(250_000_000) == "250 MB")
        #expect(bytes(1_250_000_000) == "1,25 GB")
        #expect(bytes(42_700_000_000) == "42,7 GB")
        #expect(bytes(-5) == "0 B")
        #expect(Fmt.bytes(3_400_000, in: .english) == "3.4 MB")
        #expect(Fmt.bytes(1_250_000_000, in: .english) == "1.25 GB")
    }

    @Test func agesAreReadable() {
        let now = Date()
        func ago(_ days: Double, _ language: Language = .portuguese) -> String {
            Fmt.age(now.addingTimeInterval(-days * 86_400), now: now, in: language)
        }
        #expect(ago(0.2) == "hoje")
        #expect(ago(1.5) == "há 1 dia")
        #expect(ago(5) == "há 5 dias")
        #expect(ago(21) == "há 3 semanas")
        #expect(ago(90) == "há 3 meses")
        #expect(ago(800) == "há 2 anos")
        #expect(ago(0.2, .english) == "today")
        #expect(ago(1.5, .english) == "1 day ago")
        #expect(ago(5, .english) == "5 days ago")
        #expect(ago(21, .english) == "3 weeks ago")
        #expect(ago(7, .english) == "7 days ago")
        #expect(ago(14, .english) == "2 weeks ago")
        #expect(ago(90, .english) == "3 months ago")
        #expect(ago(800, .english) == "2 years ago")
    }

    @Test func languageFollowsTheSystem() {
        #expect(Language.resolve(override: nil, preferred: ["pt-BR", "en-US"]) == .portuguese)
        #expect(Language.resolve(override: nil, preferred: ["pt-PT"]) == .portuguese)
        #expect(Language.resolve(override: nil, preferred: ["en-US", "pt-BR"]) == .english)
        #expect(Language.resolve(override: nil, preferred: ["es-ES", "pt-BR"]) == .english)
        #expect(Language.resolve(override: nil, preferred: ["de"]) == .english)
        #expect(Language.resolve(override: nil, preferred: []) == .english)
        #expect(Language.resolve(override: "en", preferred: ["pt-BR"]) == .english)
        #expect(Language.resolve(override: "pt_BR", preferred: ["en"]) == .portuguese)
        #expect(Language.resolve(override: "xx", preferred: ["pt-BR"]) == .portuguese)
    }

    @Test func sizesAreParsed() {
        #expect(Fmt.parseBytes("500") == 500)
        #expect(Fmt.parseBytes("50MB") == 50_000_000)
        #expect(Fmt.parseBytes("1.5gb") == 1_500_000_000)
        #expect(Fmt.parseBytes("1,5 GB") == 1_500_000_000)
        #expect(Fmt.parseBytes("10k") == 10_000)
        #expect(Fmt.parseBytes("abc") == nil)
        #expect(Fmt.parseBytes("-1MB") == nil)
        #expect(Fmt.parseBytes("infgb") == nil)
        #expect(Fmt.parseBytes("") == nil)
    }

    @Test func missingConfigKeysFallBackToDefaults() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data("{\"roots\":[\"~/code\"],\"staleDays\":30}".utf8))
        #expect(config.roots == ["~/code"])
        #expect(config.staleDays == 30)
        #expect(config.caches == Config().caches)
        #expect(config.minBytes == Config().minBytes)
        #expect(Config.load(from: URL(fileURLWithPath: "/nonexistent/config.json")) == Config())
    }

    @Test func argumentsAreParsed() throws {
        var options = try Arguments.parse([])
        #expect(options.command == .scan && options.paths.isEmpty && options.only == nil)

        options = try Arguments.parse(["clean", "/a", "/b", "--only", "node_modules,worktrees", "--min-size=100MB",
                                       "--older-than", "30d", "--include-risky", "-y", "--dry-run", "--json"])
        #expect(options.command == .clean)
        #expect(options.paths == ["/a", "/b"])
        #expect(options.only == [.dependencies, .worktree])
        #expect(options.minBytes == 100_000_000)
        let olderThan: TimeInterval = options.olderThan ?? -1
        #expect(olderThan == 2_592_000.0)
        #expect(options.includeRisky && options.yes && options.dryRun && options.json)

        #expect(!options.all)
        options = try Arguments.parse(["clean", "--all"])
        #expect(options.all && options.olderThan == nil)
        // No minimum age is the same as asking for everything.
        options = try Arguments.parse(["clean", "--older-than", "0d"])
        #expect(options.all && options.olderThan == nil)

        // A first word that is not a command is a folder.
        options = try Arguments.parse(["projects", "clean"])
        #expect(options.command == .scan && options.paths == ["projects", "clean"])
        options = try Arguments.parse(["scan", "--", "--odd-name"])
        #expect(options.paths == ["--odd-name"])

        // Compared as plain doubles: seconds in 14, 180 and 365 days, 12 hours, 7 days.
        let ages: [(String, TimeInterval)] = [("2w", 1_209_600), ("6m", 15_552_000), ("1y", 31_536_000),
                                              ("12h", 43_200), ("7", 604_800)]
        for (text, seconds) in ages {
            let parsed: TimeInterval = Arguments.parseAge(text) ?? -1
            #expect(parsed == seconds, "\(text)")
        }
        let unparsed = Arguments.parseAge("soon")
        #expect(unparsed == nil)

        #expect(throws: UsageError.self) { try Arguments.parse(["--nope"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["--only", "everything"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["--min-size"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["--older-than", "soon"]) }
        #expect(throws: UsageError.self) { try Arguments.parse(["--yes=1"]) }
    }
}
