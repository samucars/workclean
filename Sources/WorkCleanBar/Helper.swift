import Foundation
import WorkCleanCore

/// The app binary run again as a short-lived child (`WorkCleanBar --helper …`).
///
/// Scanning reads millions of directory entries and peaks around 45 MB; done
/// inside the menu bar app, part of that never goes back to the system. Here
/// the peak belongs to a process that exits when the work is over. Cleaning
/// happens here too, because a `Cleaner` needs the `ScanResult` of a scan
/// made in the same process.
///
/// Protocol, one line each on standard output:
///   `P <done> <total>`          scan progress
///   `C <index> <count> <path>`  about to clean this item
///   `R <json>`                  the `CleanResult`
///   `OK` / `ERR <message>`      how a scan ended
enum Helper {
    static func run(_ arguments: [String]) -> Never {
        // The app may go away while we work: keep going instead of dying on a closed pipe.
        signal(SIGPIPE, SIG_IGN)
        switch arguments.first {
        case "scan": scan(Array(arguments.dropFirst()))
        case "clean": clean()
        default:
            emit("ERR " + L("modo desconhecido", "unknown mode"))
            exit(2)
        }
    }

    private static func emit(_ line: String) {
        let bytes = Array((line + "\n").utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
            if written <= 0 { return }
            offset += written
        }
    }

    /// Scan progress, at most a few lines per second.
    private static func progressReporter() -> @Sendable (ScanProgress) -> Void {
        let lock = NSLock()
        nonisolated(unsafe) var last = Date.distantPast
        return { progress in
            lock.lock()
            let now = Date()
            let due = now.timeIntervalSince(last) >= 0.3 || progress.done == progress.total
            if due { last = now }
            lock.unlock()
            if due { emit("P \(progress.done) \(progress.total)") }
        }
    }

    // MARK: - Scan

    /// `scan --out <file> [--threads <n>]`: scans with the saved settings and stores the snapshot.
    private static func scan(_ arguments: [String]) -> Never {
        var out = Env.snapshotURL
        var threads: Int?
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--out": if let value = rest.popFirst() { out = URL(fileURLWithPath: value) }
            case "--threads": threads = rest.popFirst().flatMap(Int.init)
            default: break
            }
        }
        let config = Env.loadConfig()
        let scanner = threads.map { Scanner(config: config, threads: $0) } ?? Scanner(config: config)
        scanner.progress = progressReporter()
        let result = scanner.scan()
        guard !result.cancelled else {
            emit("ERR " + L("cancelada", "cancelled"))
            exit(1)
        }
        do {
            try ScanSnapshot(result).save(to: out)
        } catch {
            emit("ERR " + L("não foi possível gravar o resultado: ", "could not save the result: ") + error.localizedDescription)
            exit(1)
        }
        emit("OK")
        exit(0)
    }

    // MARK: - Clean

    /// Reads a `CleanRequest`, scans again just the places it names, and
    /// cleans what still is what the owner agreed to.
    private static func clean() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let request = try? JSONDecoder().decode(CleanRequest.self, from: input) else {
            emit("ERR " + L("pedido ilegível", "unreadable request"))
            exit(2)
        }

        // Scanning only the folders of the requested items gives the same
        // ids and the same answer for them (data referenced from anywhere
        // else is never counted as freed) in seconds instead of a minute.
        // Caches live in the home folder whatever the roots are.
        var config = Env.loadConfig()
        var roots: [String] = []
        for target in request.targets where target.kind != .cache && !roots.contains(target.path) {
            roots.append(target.path)
        }
        config.roots = roots
        config.caches = config.caches && request.targets.contains { $0.kind == .cache }
        config.minBytes = 0
        let scanner = Scanner(config: config)
        scanner.progress = progressReporter()
        let scan = scanner.scan()

        let accepted = Set(request.risky)
        var result = CleanResult()
        var safe: [String] = []
        var risky: [String] = []
        var refused: [String: CleanResult.Outcome] = [:]
        for target in request.targets {
            func refuse(_ message: String) {
                refused[target.id] = .init(id: target.id, title: target.title, path: target.path,
                                           ok: false, freed: 0, message: message)
            }
            guard let item = scan.item(id: target.id) else {
                refuse(L("não foi encontrado ao conferir de novo (já apagado ou movido?)", "not found when checked again (already deleted or moved?)"))
                continue
            }
            switch item.risk {
            case .safe: safe.append(item.id)
            case .blocked: refuse(Cleaner.lockedMessage)
            case .caution:
                if accepted.contains(item.id) {
                    risky.append(item.id)
                } else {
                    refuse(L("mudou desde a varredura: ", "changed since the scan: ") + item.notes.joined(separator: ", "))
                }
            }
        }

        let count = safe.count + risky.count
        var index = 0
        var outcomes: [String: CleanResult.Outcome] = refused
        var before: Int64?
        // Two passes, so that accepting the loss of one worktree never lets
        // another one, clean when scanned, be removed with changes in it.
        for (ids, allowLoss) in [(safe, false), (risky, true)] where !ids.isEmpty {
            let cleaner = Cleaner(scan: scan)
            cleaner.allowLoss = allowLoss
            cleaner.progress = { item in
                index += 1
                emit("C \(index) \(count) \(Fmt.tilde(item.path))")
            }
            let report = cleaner.clean(ids: ids)
            if before == nil { before = report.volumeFreeBefore }
            for outcome in report.outcomes {
                outcomes[outcome.id] = .init(id: outcome.id, title: outcome.item?.title ?? outcome.id,
                                             path: outcome.item?.path ?? "", ok: outcome.ok,
                                             freed: outcome.freedBytes, message: outcome.message)
            }
        }
        // An item cleaned together with its parent has no outcome of its own.
        result.outcomes = request.targets.compactMap { outcomes[$0.id] }
        result.freedBytes = scan.reclaimable(result.cleanedIDs)
        result.volumeFreeAfter = Scanner.volumeSpace(at: scan.home).free
        result.volumeFreeBefore = before ?? result.volumeFreeAfter

        guard let data = try? JSONEncoder().encode(result) else {
            emit("ERR " + L("resultado ilegível", "unreadable result"))
            exit(1)
        }
        emit("R " + String(decoding: data, as: UTF8.self))
        exit(0)
    }
}
