import Foundation
@testable import WorkCleanCore

struct FixtureError: Error, CustomStringConvertible {
    var description: String
}

/// A throwaway tree under the temporary directory. Everything a test creates,
/// scans or deletes lives inside it; it is removed when the fixture goes away.
final class Fixture {
    let root: String
    /// The folder that gets scanned.
    var work: String { root + "/work" }
    /// Stands in for the home folder (caches, skipped folders).
    var home: String { root + "/home" }
    /// Never scanned: whatever is here must survive every test.
    var outside: String { root + "/outside" }

    init() throws {
        let base = Paths.canonical(NSTemporaryDirectory())
        root = base + "/workclean-tests-" + UUID().uuidString
        for directory in [work, home, outside] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
    }

    deinit {
        if root.contains("/workclean-tests-") { try? FileManager.default.removeItem(atPath: root) }
    }

    // MARK: Files

    func makeDirectory(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    /// Writes a file of `bytes` bytes (or holding `text`), creating its folder.
    func write(_ path: String, bytes: Int = 0, text: String? = nil) throws {
        try makeDirectory((path as NSString).deletingLastPathComponent)
        let data = text.map { Data($0.utf8) } ?? Data(repeating: 0x5A, count: bytes)
        try data.write(to: URL(fileURLWithPath: path))
    }

    func symlink(at path: String, to destination: String) throws {
        try makeDirectory((path as NSString).deletingLastPathComponent)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    func hardLink(at path: String, to existing: String) throws {
        try makeDirectory((path as NSString).deletingLastPathComponent)
        try FileManager.default.linkItem(atPath: existing, toPath: path)
    }

    /// Clones a file the way package managers do on APFS. False when the volume cannot clone.
    func clone(_ source: String, to destination: String) throws -> Bool {
        try makeDirectory((destination as NSString).deletingLastPathComponent)
        return clonefile(source, destination, 0) == 0
    }

    func exists(_ path: String) -> Bool { Paths.exists(path) }

    /// Makes a folder and everything in it look untouched for `days` days.
    func age(_ directory: String, days: Int) throws {
        let date = Date().addingTimeInterval(-Double(days) * 86_400)
        let manager = FileManager.default
        for relative in manager.enumerator(atPath: directory)?.allObjects as? [String] ?? [] {
            try manager.setAttributes([.modificationDate: date], ofItemAtPath: directory + "/" + relative)
        }
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: directory)
    }

    /// Ages a linked worktree: its files and what git records about it.
    func age(worktree path: String, of repository: String, days: Int) throws {
        let record = repository + "/.git/worktrees/" + (path as NSString).lastPathComponent
        try backdateReflog(record + "/logs/HEAD", days: days)
        try age(path, days: days)
        try age(record, days: days)
    }

    /// Ages a main checkout: its files, its git folder and its log.
    func age(repository path: String, days: Int) throws {
        try backdateReflog(path + "/.git/logs/HEAD", days: days)
        try age(path, days: days)
    }

    /// Rewrites the time of every entry of a reflog, as if it all happened `days` days ago.
    private func backdateReflog(_ path: String, days: Int) throws {
        let then = Int(Date().timeIntervalSince1970) - days * 86_400
        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map { line -> String in
            var head = line.prefix { $0 != "\t" }.split(separator: " ").map(String.init)
            guard head.count >= 2 else { return String(line) }
            head[head.count - 2] = String(then)
            return head.joined(separator: " ") + line.drop { $0 != "\t" }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Size, modification time and contents of everything in the fixture.
    func snapshot() -> [String: String] {
        var result: [String: String] = [:]
        for relative in FileManager.default.enumerator(atPath: root)?.allObjects as? [String] ?? [] {
            var info = stat()
            guard lstat(root + "/" + relative, &info) == 0 else { continue }
            var entry = "mode \(info.st_mode) size \(info.st_size) mtime \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
            if info.st_mode & S_IFMT == S_IFREG, let data = FileManager.default.contents(atPath: root + "/" + relative) {
                entry += " hash \(data.hashValue)"
            }
            result[relative] = entry
        }
        return result
    }

    /// The text of a file, or nil when it cannot be read.
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// Bytes the file takes on disk.
    func allocated(_ path: String) -> Int64 {
        var info = stat()
        return lstat(path, &info) == 0 ? Int64(info.st_blocks) * 512 : -1
    }

    /// A `package.json` (unless there is one) and a `node_modules` with one package of `bytes` bytes.
    @discardableResult
    func nodeModules(in directory: String, bytes: Int = 16_384) throws -> String {
        if !exists(directory + "/package.json") {
            try write(directory + "/package.json", text: "{\"name\":\"fixture\"}\n")
        }
        try write(directory + "/node_modules/pkg/index.js", bytes: bytes)
        return directory + "/node_modules"
    }

    // MARK: Git

    /// Runs git with a neutral configuration, so the tests neither depend on nor touch the user's.
    @discardableResult
    func git(_ arguments: [String], in directory: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                             "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main",
                             "-c", "protocol.file.allow=always"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        for inherited in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"] { environment[inherited] = nil }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FixtureError(description: "git \(arguments.joined(separator: " ")) failed: \(errors)")
        }
        return output
    }

    /// Output of a git command, for use inside expectations; a marker when it fails.
    func gitOutput(_ arguments: [String], in directory: String) -> String {
        (try? git(arguments, in: directory)) ?? "<git failed>"
    }

    /// A repository in the scanned folder with one commit on `main`, pushed
    /// to a bare remote kept outside it. `node_modules` is ignored.
    func repository(_ name: String) throws -> String {
        let path = work + "/" + name
        let remote = root + "/remotes/" + name + ".git"
        try makeDirectory(path)
        try makeDirectory(remote)
        try git(["init", "--bare", "-b", "main"], in: remote)
        try git(["init", "-b", "main"], in: path)
        try write(path + "/README.md", text: "fixture\n")
        try write(path + "/.gitignore", text: "node_modules/\n")
        try write(path + "/package.json", text: "{\"name\":\"\(name)\"}\n")
        try git(["add", "."], in: path)
        try git(["commit", "-m", "first"], in: path)
        try git(["remote", "add", "origin", remote], in: path)
        try git(["push", "-u", "origin", "main"], in: path)
        return path
    }

    /// A linked worktree on a new branch (or a detached HEAD) starting at `main`.
    func worktree(of repository: String, named name: String, detached: Bool = false, at location: String? = nil) throws -> String {
        let path = (location ?? work) + "/" + name
        try git(["worktree", "add"] + (detached ? ["--detach", path] : ["-b", name, path]), in: repository)
        return path
    }

    /// Adds a commit to the checkout at `path`.
    func commit(in path: String, file: String = "change.txt") throws {
        try write(path + "/" + file, text: UUID().uuidString)
        try git(["add", file], in: path)
        try git(["commit", "-m", "change"], in: path)
    }

    // MARK: Scanning

    func scan(roots: [String]? = nil, caches: Bool = false, staleDays: Int = 14) -> ScanResult {
        var config = Config()
        config.roots = roots ?? [work]
        config.caches = caches
        config.minBytes = 0
        config.staleDays = staleDays
        let scanner = Scanner(config: config, threads: 3)
        scanner.home = home
        return scanner.scan()
    }
}

extension ScanResult {
    func items(_ kind: ItemKind) -> [Item] { items.filter { $0.kind == kind } }
    func worktree(at path: String) -> Item? { item(id: "wt:" + path) }
    func dependencies(at path: String) -> Item? { item(id: "deps:" + path) }
}
