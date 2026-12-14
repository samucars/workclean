import Foundation

/// A repository whose worktrees are tracked.
struct RepoRef: Hashable {
    /// The shared git directory (`<repo>/.git`, or the folder of a bare repository).
    var gitDir: String
    /// The main checkout; nil for a bare repository.
    var mainPath: String?

    var name: String {
        if let mainPath { return (mainPath as NSString).lastPathComponent }
        let last = (gitDir as NSString).lastPathComponent
        if last.hasPrefix(".") {
            return ((gitDir as NSString).deletingLastPathComponent as NSString).lastPathComponent
        }
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    /// Arguments that make git operate on this repository.
    var gitArguments: [String] {
        mainPath.map { ["-C", $0] } ?? ["--git-dir", gitDir]
    }
}

/// A linked worktree as recorded in `<gitDir>/worktrees/<name>`.
struct LinkedWorktree {
    var name: String
    var adminDir: String
    var path: String
    var branch: String?
    var locked: Bool
    /// False when the folder is gone and only git's record remains.
    var exists: Bool

    /// Submodules were checked out in this worktree.
    var hasSubmodules: Bool { Paths.isDirectory(adminDir + "/modules") }

    /// A record worth dropping: the folder is gone for good and the record
    /// keeps nothing. A record with a detached HEAD may be the only thing
    /// holding its commits, and a folder on a disk that is not plugged in is
    /// not gone.
    var isSafelyStale: Bool {
        guard !exists, !locked, branch != nil else { return false }
        let parts = path.split(separator: "/")
        if parts.count >= 2, parts[0] == "Volumes", !Paths.exists("/Volumes/" + parts[1]) { return false }
        return true
    }
}

/// What `git status` says about a checkout.
struct WorkingTreeStatus {
    /// Tracked files with staged or unstaged changes.
    var changed = 0
    /// Files that are neither tracked nor ignored.
    var untracked = 0
}

struct BranchInfo {
    var hasUpstream = false
    var upstreamGone = false
    var ahead = 0
    var merged = false
}

enum Git {
    static let executable: String? = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
        var ok: Bool { status == 0 }
        var lines: [String] { stdout.split(separator: "\n").map(String.init) }
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    /// Runs git and waits for it. Returns nil when git is missing or cannot start.
    static func run(_ arguments: [String], timeout: TimeInterval = 30) -> Output? {
        guard let executable else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        // A repository set up with the file system monitor would have `git
        // status` start a daemon and create its files inside the repository.
        process.arguments = ["-c", "core.fsmonitor=false"] + arguments
        var environment = ProcessInfo.processInfo.environment
        // Never write to a repository just to look at it, and never wait for input.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        for inherited in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"] {
            environment[inherited] = nil
        }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let errors = Box()
        let reading = DispatchGroup()
        DispatchQueue.global().async(group: reading) {
            errors.data = err.fileHandleForReading.readDataToEndOfFile()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        reading.wait()
        process.waitUntilExit()
        killer.cancel()
        return Output(status: process.terminationStatus,
                      stdout: String(decoding: data, as: UTF8.self),
                      stderr: String(decoding: errors.data, as: UTF8.self))
    }

    /// When the last entry of a reflog was written (Unix seconds); 0 when
    /// there is none. The entry's own timestamp is read because the file's
    /// modification time changes whenever git rewrites the log (`git gc`,
    /// `git reflog expire`), which says nothing about the checkout being used.
    static func lastReflogTime(_ path: String) -> Int {
        guard let file = FileHandle(forReadingAtPath: path) else { return 0 }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        let wanted: UInt64 = 16_384
        guard size > 0, (try? file.seek(toOffset: size > wanted ? size - wanted : 0)) != nil,
              let data = try? file.readToEnd() else { return 0 }
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).last else { return 0 }
        // "<old> <new> <name> <email> <seconds> <zone>\t<message>"
        let fields = line.prefix { $0 != "\t" }.split(separator: " ")
        guard fields.count >= 2, let seconds = Int(fields[fields.count - 2]) else { return 0 }
        return seconds
    }

    private static func firstLine(of path: String) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func resolve(_ path: String, relativeTo base: String) -> String {
        Paths.canonical(path.hasPrefix("/") ? path : base + "/" + path)
    }

    /// For a folder whose `.git` is a file: the repository it is a linked
    /// worktree of. Nil for submodules and anything unreadable.
    static func repository(ofLinkedCheckout dir: String) -> RepoRef? {
        guard let line = firstLine(of: dir + "/.git"), line.hasPrefix("gitdir:") else { return nil }
        let adminDir = resolve(String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces), relativeTo: dir)
        guard ((adminDir as NSString).deletingLastPathComponent as NSString).lastPathComponent == "worktrees",
              let common = firstLine(of: adminDir + "/commondir") else { return nil }
        return repository(gitDir: resolve(common, relativeTo: adminDir))
    }

    static func repository(gitDir: String) -> RepoRef {
        let isBare = (gitDir as NSString).lastPathComponent != ".git"
        return RepoRef(gitDir: gitDir, mainPath: isBare ? nil : (gitDir as NSString).deletingLastPathComponent)
    }

    /// Reads the worktree records straight from the git directory: no process needed.
    /// A record whose folder now holds something else (another repository, a
    /// worktree of another record) is left out: it is neither ours to remove
    /// nor a leftover to prune.
    static func linkedWorktrees(of repo: RepoRef) -> [LinkedWorktree] {
        let base = repo.gitDir + "/worktrees"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base) else { return [] }
        return names.sorted().compactMap { name in
            let adminDir = base + "/" + name
            guard Paths.isDirectory(adminDir), let pointer = firstLine(of: adminDir + "/gitdir") else { return nil }
            // The record points at `<worktree>/.git`.
            let dotGit = pointer.hasPrefix("/") ? pointer : adminDir + "/" + pointer
            guard (dotGit as NSString).lastPathComponent == ".git" else { return nil }
            let folder = (dotGit as NSString).deletingLastPathComponent
            let exists = Paths.exists(folder)
            if exists, !isCheckout(folder, of: adminDir) { return nil }
            var branch: String?
            if let head = firstLine(of: adminDir + "/HEAD"), head.hasPrefix("ref: refs/heads/") {
                branch = String(head.dropFirst("ref: refs/heads/".count))
            }
            return LinkedWorktree(name: name, adminDir: adminDir, path: Paths.canonical(folder), branch: branch,
                                  locked: Paths.exists(adminDir + "/locked"), exists: exists)
        }
    }

    /// Whether `folder` is the linked worktree recorded in `adminDir`: its
    /// `.git` must be a file pointing back at that record. This is what tells
    /// a linked worktree from a main checkout, whose `.git` is a directory.
    static func isCheckout(_ folder: String, of adminDir: String) -> Bool {
        let dotGit = folder + "/.git"
        guard Paths.isRegularFile(dotGit), let line = firstLine(of: dotGit), line.hasPrefix("gitdir:") else { return false }
        let target = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        return resolve(target, relativeTo: folder) == Paths.canonical(adminDir)
    }

    /// Upstream and merge state of every local branch.
    static func branches(of repo: RepoRef) -> [String: BranchInfo] {
        let format = "%(refname)%09%(upstream)%09%(upstream:track,nobracket)%09%(symref)"
        guard let listing = run(repo.gitArguments + ["for-each-ref", "--format=" + format, "refs/heads",
                                                     "refs/remotes/origin/HEAD", "refs/remotes/origin/main",
                                                     "refs/remotes/origin/master"]), listing.ok else { return [:] }
        var result: [String: BranchInfo] = [:]
        var known = Set<String>()
        var originHead: String?
        for line in listing.lines {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { continue }
            known.insert(fields[0])
            if fields[0] == "refs/remotes/origin/HEAD" {
                originHead = fields[3].isEmpty ? nil : fields[3]
                continue
            }
            guard fields[0].hasPrefix("refs/heads/") else { continue }
            var info = BranchInfo()
            info.hasUpstream = !fields[1].isEmpty
            info.upstreamGone = fields[2] == "gone"
            for part in fields[2].split(separator: ",") {
                let words = part.split(separator: " ")
                if words.count == 2, words[0] == "ahead" { info.ahead = Int(words[1]) ?? 0 }
            }
            result[String(fields[0].dropFirst("refs/heads/".count))] = info
        }

        let candidates = [originHead, "refs/remotes/origin/main", "refs/remotes/origin/master",
                          "refs/heads/main", "refs/heads/master"].compactMap { $0 }
        if let mainline = candidates.first(where: known.contains),
           let merged = run(repo.gitArguments + ["for-each-ref", "--merged", mainline,
                                                 "--format=%(refname)", "refs/heads"]), merged.ok {
            for ref in merged.lines where ref.hasPrefix("refs/heads/") {
                result[String(ref.dropFirst("refs/heads/".count))]?.merged = true
            }
        }
        return result
    }

    /// Changed and untracked files; ignored files do not count. Nil when unknown.
    static func status(in worktree: String) -> WorkingTreeStatus? {
        guard let status = run(["-C", worktree, "status", "--porcelain", "--untracked-files=normal"], timeout: 60),
              status.ok else { return nil }
        var result = WorkingTreeStatus()
        for line in status.lines {
            if line.hasPrefix("??") { result.untracked += 1 } else { result.changed += 1 }
        }
        return result
    }

    /// Commits reachable from HEAD that no remote and no other local branch
    /// has. For a detached HEAD these are lost when the worktree goes away;
    /// for a branch they survive only in that local branch. Nil when unknown.
    static func unsavedCommits(in worktree: String, branch: String?) -> Int? {
        var arguments = ["-C", worktree, "rev-list", "--count", "HEAD", "--not"]
        if let branch { arguments.append("--exclude=" + branch) }
        arguments += ["--branches", "--remotes"]
        guard let output = run(arguments, timeout: 60), output.ok else { return nil }
        return Int(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
