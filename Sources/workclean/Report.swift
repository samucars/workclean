import Foundation
import WorkCleanCore

/// The findings left after the command line filters, and what to do with them.
struct Selection {
    var scan: ScanResult
    /// Items that pass the filters, in scan order.
    var listed: [Item]
    /// Listed items `clean` deletes with these options.
    var chosen: [Item]
    /// The idle-only default applies: neither `--all` nor `--older-than` was given.
    var idleOnly: Bool
    var staleDays: Int
    /// What adding `--all` to the same command would add.
    var moreWithAll: (count: Int, bytes: Int64) = (0, 0)
    /// What adding `--include-risky` to the same command would add.
    var moreWithRisky: (count: Int, bytes: Int64) = (0, 0)
    /// Listed worktrees that are locked: never removed.
    var locked: Int

    var chosenBytes: Int64 { scan.reclaimable(chosen.map(\.id)) }

    init(scan: ScanResult, options: Options, staleDays: Int, now: Date = Date()) {
        self.scan = scan
        self.staleDays = staleDays
        let listed = scan.items.filter { item in
            if let only = options.only, !only.contains(item.kind) { return false }
            if let minimum = options.minBytes, item.reclaimBytes < minimum { return false }
            if let age = options.olderThan {
                // Without a date nobody can say it is old enough.
                guard let last = item.lastActivity, now.timeIntervalSince(last) >= age else { return false }
            }
            return true
        }
        self.listed = listed
        // An explicit age already filtered the list; otherwise only idle items are taken.
        let everything = options.all || options.olderThan != nil
        idleOnly = !everything
        locked = listed.filter { $0.risk == .blocked }.count

        func choose(everything: Bool, includeRisky: Bool) -> [Item] {
            listed.filter { item in
                switch item.risk {
                case .blocked:
                    return false
                case .safe:
                    return everything || item.suggested
                case .caution:
                    guard includeRisky else { return false }
                    if everything { return true }
                    // The core never suggests a risky worktree, so its age is checked here.
                    guard let last = item.lastActivity else { return false }
                    return now.timeIntervalSince(last) >= TimeInterval(staleDays) * 86_400
                }
            }
        }
        let chosen = choose(everything: everything, includeRisky: options.includeRisky)
        self.chosen = chosen
        let bytes = scan.reclaimable(chosen.map(\.id))
        func extra(_ wider: [Item]) -> (Int, Int64) {
            (wider.count - chosen.count, scan.reclaimable(wider.map(\.id)) - bytes)
        }
        if !everything { moreWithAll = extra(choose(everything: true, includeRisky: options.includeRisky)) }
        if !options.includeRisky { moreWithRisky = extra(choose(everything: everything, includeRisky: true)) }
    }
}

enum Report {
    private static let kindOrder: [ItemKind] = [.worktree, .dependencies, .cache, .staleRecords]

    private static func heading(_ kind: ItemKind) -> String {
        switch kind {
        case .worktree: return "Worktrees"
        case .dependencies: return "node_modules"
        case .cache: return "Caches de ferramentas"
        case .staleRecords: return "Registros de worktrees apagadas"
        }
    }

    private static func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
        let missing = max(0, width - text.count)
        let fill = String(repeating: " ", count: missing)
        return right ? fill + text : text + fill
    }

    private static func line(for item: Item, starred: Bool, now: Date) -> String {
        let mark = (starred ? "*" : " ") + (item.risk == .blocked ? "x" : item.isRisky ? "!" : " ")
        let size = item.kind == .staleRecords ? "—" : Fmt.bytes(item.reclaimBytes)
        let age = item.lastActivity.map { Fmt.age($0, now: now) } ?? "—"

        var what: String
        var notes = item.notes
        switch item.kind {
        case .worktree:
            what = Fmt.tilde(item.path) + "  [" + item.group + " · " + item.title + "]"
        case .dependencies:
            what = item.targets.count == 1 ? Fmt.tilde(item.targets[0]) : Fmt.tilde(item.path) + " (\(item.targets.count) pastas node_modules)"
            notes = item.parentID != nil ? ["dentro de uma worktree"] : []
        case .cache:
            what = item.title + "  " + item.targets.map(Fmt.tilde).joined(separator: ", ")
        case .staleRecords:
            what = Fmt.tilde(item.path) + "  " + item.title
        }
        // What cleaning it together with its sharers adds, and what Finder shows for it.
        var extras: [String] = []
        if item.sharedBytes > 0 { extras.append("+\(Fmt.bytes(item.sharedBytes)) compart.") }
        if item.apparentBytes > item.reclaimBytes + max(item.reclaimBytes / 10, 1_000_000) {
            extras.append("ocupa \(Fmt.bytes(item.apparentBytes))")
        }
        var tail = notes.isEmpty ? "" : "  — " + notes.joined(separator: ", ")
        if !extras.isEmpty { tail += "  (" + extras.joined(separator: ", ") + ")" }
        return "\(mark) \(pad(size, 9, right: true))  \(pad(age, 13)) \(what)\(tail)"
    }

    /// Items grouped by kind, biggest group and biggest item first. The
    /// items in `starred` get a `*` in front.
    static func listing(_ items: [Item], in scan: ScanResult, starred: Set<String> = [], now: Date = Date()) -> String {
        var groups: [(kind: ItemKind, items: [Item], bytes: Int64)] = []
        for kind in kindOrder {
            let members = items.filter { $0.kind == kind }.sorted { a, b in
                a.reclaimBytes != b.reclaimBytes ? a.reclaimBytes > b.reclaimBytes : a.path < b.path
            }
            if !members.isEmpty { groups.append((kind, members, scan.reclaimable(members.map(\.id)))) }
        }
        groups.sort { $0.bytes > $1.bytes }

        var lines: [String] = []
        for group in groups {
            let count = Fmt.count(group.items.count, "item", "itens")
            let total = group.kind == .staleRecords ? "" : " · " + Fmt.bytes(group.bytes)
            lines.append("\(heading(group.kind)) (\(count))\(total)")
            lines += group.items.map { line(for: $0, starred: starred.contains($0.id), now: now) }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func scanText(_ selection: Selection) -> String {
        let scan = selection.scan
        guard !selection.listed.isEmpty else {
            return "Nada encontrado para limpar em " + scan.roots.map(Fmt.tilde).joined(separator: ", ") + ".\n"
        }
        var text = listing(selection.listed, in: scan, starred: Set(selection.chosen.map(\.id)))
        let safe = selection.listed.filter { !$0.isRisky }
        text += "\nTotal recuperável: \(Fmt.bytes(scan.reclaimable(safe.map(\.id)))) em \(Fmt.count(safe.count, "item", "itens"))"
        let taken = "\(Fmt.bytes(selection.chosenBytes)) em \(Fmt.count(selection.chosen.count, "item", "itens"))"
        if selection.idleOnly {
            text += "\n  * o que `workclean clean` apaga por padrão: \(taken)"
            text += " (seguros e parados há \(Fmt.count(selection.staleDays, "dia", "dias")) ou mais; o resto, com --all)"
        } else {
            text += "\n  * o que `workclean clean` apagaria com estas opções: \(taken)"
        }
        let risky = selection.listed.filter(\.isRisky)
        if !risky.isEmpty {
            let extra = scan.reclaimable(selection.listed.map(\.id)) - scan.reclaimable(safe.map(\.id))
            text += "\n  + \(Fmt.bytes(extra)) em \(Fmt.count(risky.count, "worktree arriscada", "worktrees arriscadas"))"
            text += " (!: trabalho não salvo, só com --include-risky · x: trancada, nunca removida)"
        }
        text += "\nEspaço livre no disco: \(Fmt.bytes(scan.volumeFree)) de \(Fmt.bytes(scan.volumeTotal))"
        text += "\n\(scan.filesSeen) arquivos examinados em \(String(format: "%.1f", scan.duration).replacingOccurrences(of: ".", with: ",")) s."
        text += " Para apagar: workclean clean\n"
        return text
    }

    /// What `clean` is about to delete, and what it is leaving behind and why.
    static func planText(_ selection: Selection, dryRun: Bool) -> String {
        var text = dryRun ? "Simulação (--dry-run): nada será apagado.\n\n" : ""
        text += listing(selection.chosen, in: selection.scan)
        text += "\n\(dryRun ? "Seria liberado" : "A liberar"): \(Fmt.bytes(selection.chosenBytes)) em \(Fmt.count(selection.chosen.count, "item", "itens"))\n"
        if selection.chosen.contains(where: { $0.kind == .worktree }) {
            text += "Atenção: remover uma worktree apaga também os arquivos que o git ignora dentro dela (ex.: .env).\n"
        }
        text += leftOutText(selection)
        return text
    }

    /// One line per reason something listed by `scan` is not being cleaned.
    static func leftOutText(_ selection: Selection) -> String {
        var lines: [String] = []
        if selection.moreWithAll.count > 0 {
            lines.append("  com --all: mais \(Fmt.bytes(selection.moreWithAll.bytes)) em "
                + Fmt.count(selection.moreWithAll.count, "item seguro", "itens seguros")
                + " usados nos últimos \(Fmt.count(selection.staleDays, "dia", "dias")) (ou que exigem reinstalação manual)")
        }
        if selection.moreWithRisky.count > 0 {
            lines.append("  com --include-risky: mais \(Fmt.bytes(selection.moreWithRisky.bytes)) em "
                + Fmt.count(selection.moreWithRisky.count, "worktree arriscada", "worktrees arriscadas")
                + " (trabalho não salvo seria perdido)")
        }
        if selection.locked > 0 {
            lines.append("  " + Fmt.count(selection.locked, "worktree trancada nunca é removida", "worktrees trancadas nunca são removidas"))
        }
        return lines.isEmpty ? "" : "Fora desta limpeza:\n" + lines.joined(separator: "\n") + "\n"
    }

    static func outcomeText(_ report: CleanReport) -> String {
        var lines: [String] = []
        for outcome in report.outcomes {
            let name = outcome.item.map { item -> String in
                switch item.kind {
                case .worktree, .staleRecords: return Fmt.tilde(item.path)
                case .dependencies: return item.targets.count == 1 ? Fmt.tilde(item.targets[0]) : Fmt.tilde(item.path) + " (node_modules)"
                case .cache: return item.title
                }
            } ?? outcome.id
            if outcome.ok {
                let remark = outcome.message.map { " (\($0))" } ?? ""
                lines.append("  apagado  \(pad(Fmt.bytes(outcome.freedBytes), 9, right: true))  \(name)\(remark)")
            } else {
                lines.append("  FALHOU              \(name): \(outcome.message ?? "erro desconhecido")")
            }
        }
        let failed = report.failures.count
        lines.append("")
        lines.append("Liberado: \(Fmt.bytes(report.freedBytes)) em \(Fmt.count(report.outcomes.count - failed, "item", "itens"))"
            + (failed > 0 ? " · \(Fmt.count(failed, "falha", "falhas"))" : ""))
        lines.append("Espaço livre no disco: \(Fmt.bytes(report.volumeFreeBefore)) → \(Fmt.bytes(report.volumeFreeAfter))")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - JSON

    private struct JSONItem: Encodable {
        var id: String
        var kind: String
        var path: String
        var title: String
        var group: String
        var targets: [String]
        var reclaimBytes: Int64
        var sharedBytes: Int64
        var apparentBytes: Int64
        var lastActivity: Date?
        var risk: String
        var risky: Bool
        var parentID: String?
        var worktree: WorktreeState?
        var notes: [String]
        /// `clean` with the same options deletes it.
        var selected: Bool
        /// Safe and idle: what `clean` takes with no options.
        var suggested: Bool

        init(_ item: Item, selected: Bool) {
            id = item.id
            kind = Arguments.name(of: item.kind)
            path = item.path
            title = item.title
            group = item.group
            targets = item.targets
            reclaimBytes = item.reclaimBytes
            sharedBytes = item.sharedBytes
            apparentBytes = item.apparentBytes
            lastActivity = item.lastActivity
            risk = item.risk.rawValue
            risky = item.isRisky
            parentID = item.parentID
            worktree = item.worktree
            notes = item.notes
            self.selected = selected
            suggested = item.suggested
        }
    }

    private struct JSONOutcome: Encodable {
        var id: String
        var ok: Bool
        var freedBytes: Int64
        var message: String?
    }

    private struct JSONReport: Encodable {
        var command: String
        var roots: [String]
        var dryRun: Bool?
        var items: [JSONItem]
        /// Freed by cleaning every selected item together.
        var totalBytes: Int64
        /// Extra bytes freed by adding `--include-risky` to the same command.
        var riskyBytes: Int64
        /// Extra bytes freed by adding `--all` to the same command.
        var moreWithAllBytes: Int64
        /// Days without activity before `clean` takes an item by default.
        var staleDays: Int
        var volumeFree: Int64
        var volumeTotal: Int64
        var filesSeen: Int
        var duration: Double
        var outcomes: [JSONOutcome]?
        var freedBytes: Int64?
        var volumeFreeAfter: Int64?
    }

    /// Machine output. `selected` marks what `clean` deletes (or would delete).
    static func json(_ selection: Selection, command: Command, dryRun: Bool, clean: CleanReport?) -> String {
        let scan = selection.scan
        let chosen = Set(selection.chosen.map(\.id))
        var report = JSONReport(command: command == .clean ? "clean" : "scan", roots: scan.roots,
                                dryRun: command == .clean ? dryRun : nil,
                                items: selection.listed.map { JSONItem($0, selected: chosen.contains($0.id)) },
                                totalBytes: selection.chosenBytes, riskyBytes: selection.moreWithRisky.bytes,
                                moreWithAllBytes: selection.moreWithAll.bytes, staleDays: selection.staleDays,
                                volumeFree: scan.volumeFree, volumeTotal: scan.volumeTotal,
                                filesSeen: scan.filesSeen, duration: scan.duration)
        if let clean {
            report.outcomes = clean.outcomes.map { JSONOutcome(id: $0.id, ok: $0.ok, freedBytes: $0.freedBytes, message: $0.message) }
            report.freedBytes = clean.freedBytes
            report.volumeFreeAfter = clean.volumeFreeAfter
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report) else { return "{}\n" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
