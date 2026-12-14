import Foundation
import WorkCleanCore

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data(("workclean: " + message + "\n").utf8))
    exit(code)
}

/// One status line on the terminal, rewritten in place; silent when stderr is not a terminal.
final class StatusLine: @unchecked Sendable {
    private let enabled = isatty(STDERR_FILENO) != 0
    private let lock = NSLock()
    private var lastShown = Date.distantPast

    func show(_ text: String, force: Bool = false) {
        guard enabled else { return }
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard force || now.timeIntervalSince(lastShown) >= 0.1 else { return }
        lastShown = now
        FileHandle.standardError.write(Data(("\r\u{1B}[K" + String(text.prefix(100))).utf8))
    }

    func clear() {
        guard enabled else { return }
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardError.write(Data("\r\u{1B}[K".utf8))
    }
}

let options: Options
do {
    options = try Arguments.parse(Array(CommandLine.arguments.dropFirst()))
} catch let error as UsageError {
    fail(error.message + L("\nVeja: workclean --help", "\nSee: workclean --help"), code: 2)
} catch {
    fail("\(error)", code: 2)
}

if options.showHelp {
    print(Arguments.help)
    exit(0)
}
if options.showVersion {
    print("workclean \(WorkClean.version)")
    exit(0)
}

let cleaning = options.command == .clean
if cleaning, !options.yes, !options.dryRun {
    if options.json {
        fail(L("com --json o clean exige --yes ou --dry-run", "with --json, clean needs --yes or --dry-run"), code: 2)
    }
    // Refuse before scanning: nobody is there to answer the question.
    if isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0 {
        fail(L("sem terminal interativo não há como confirmar. Use --yes para apagar sem perguntar "
                + "ou --dry-run para simular. Nada foi apagado.",
               "there is no interactive terminal to confirm. Use --yes to delete without asking "
                + "or --dry-run to simulate. Nothing was deleted."), code: 3)
    }
}

var config = Config.load()
if !options.paths.isEmpty {
    for path in options.paths {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            fail(L("não é uma pasta: ", "not a folder: ") + path, code: 2)
        }
    }
    config.roots = options.paths
    config.caches = false
}
if let only = options.only {
    // Caches are tied to the home folder, not to the folders given.
    config.caches = only.contains(.cache)
}
if let minimum = options.minBytes {
    config.minBytes = minimum
}

let status = StatusLine()
let scanner = Scanner(config: config, threads: max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)))
scanner.progress = { progress in
    status.show(L("Medindo… ", "Measuring… ") + "\(progress.done)/\(progress.total)  \(Fmt.tilde(progress.path))")
}
status.show(L("Procurando repositórios e projetos…", "Looking for repositories and projects…"), force: true)
let scan = scanner.scan()
status.clear()

let selection = Selection(scan: scan, options: options, staleDays: config.staleDays)

guard cleaning else {
    print(options.json ? Report.json(selection, command: .scan, dryRun: false, clean: nil) : Report.scanText(selection),
          terminator: "")
    exit(0)
}

if selection.chosen.isEmpty || options.dryRun {
    if options.json {
        print(Report.json(selection, command: .clean, dryRun: options.dryRun, clean: nil), terminator: "")
    } else if selection.chosen.isEmpty {
        print(L("Nada a limpar com estas opções.\n", "Nothing to clean with these options.\n") + Report.leftOutText(selection), terminator: "")
    } else {
        print(Report.planText(selection, dryRun: true), terminator: "")
    }
    exit(0)
}

if !options.json {
    print(Report.planText(selection, dryRun: false), terminator: "")
}
if !options.yes {
    print(L("\nIsto apaga em definitivo: nada vai para a Lixeira. Continuar? [s/N] ",
            "\nThis deletes permanently: nothing goes to the Trash. Continue? [y/N] "), terminator: "")
    fflush(stdout)
    let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    guard ["s", "sim", "y", "yes"].contains(answer) else {
        print(L("Cancelado. Nada foi apagado.", "Cancelled. Nothing was deleted."))
        exit(3)
    }
}

let cleaner = Cleaner(scan: scan)
cleaner.allowLoss = options.includeRisky
cleaner.progress = { item in
    status.show(L("Apagando ", "Deleting ") + Fmt.tilde(item.path) + "…", force: true)
}
let report = cleaner.clean(ids: selection.chosen.map(\.id))
status.clear()

if options.json {
    print(Report.json(selection, command: .clean, dryRun: false, clean: report), terminator: "")
} else {
    print("\n" + Report.outcomeText(report), terminator: "")
}
exit(report.failures.isEmpty ? 0 : 1)
