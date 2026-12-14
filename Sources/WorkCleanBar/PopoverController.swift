import AppKit
import WorkCleanCore

/// The window under the menu bar icon, laid out in the guide's fixed bands:
/// header 48, summary 64, shortcuts 52, list 336, footer 60 (500 × 560 pt).
/// The list is a table whose rows are single drawn views (only the visible
/// ones exist); confirmations, progress and results are one drawn pane that
/// replaces the summary, shortcuts and list. Created when the popover opens
/// and released when it closes; the pane is released as soon as it goes away.
final class PopoverController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case group(name: String, selectable: [String], total: Int64)
        case item(Item)
    }

    /// A question that takes over the popover until it is answered.
    private enum Pending {
        case risky(Item)
        case clean(CleanRequest, total: Int64)
    }

    static let size = NSSize(width: 500, height: 560)

    private unowned let app: AppController
    private var snapshot: ScanSnapshot?
    private var rows: [Row] = []
    private var pending: Pending?
    private var staleDays = 14

    private var header: HeaderView!
    private var summary: SummaryView!
    private var shortcuts: ShortcutBar!
    private var footer: FooterView!
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var pane: PaneView?
    /// The pane shows the cleaning progress (only its lines change while it runs).
    private var paneIsCleaning = false

    init(app: AppController) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Views

    override func loadView() {
        let width = Self.size.width
        let root = RootView(frame: NSRect(origin: .zero, size: Self.size))
        header = HeaderView(frame: NSRect(x: 0, y: 0, width: width, height: 48), target: self,
                            refresh: #selector(scanNow), menu: #selector(showMenu(_:)))
        summary = SummaryView(frame: NSRect(x: 0, y: 48, width: width, height: 64))
        let segments = [
            SegmentButton("Sugeridos", id: "select-suggested", target: self, action: #selector(selectSuggested)),
            SegmentButton("Tudo sem risco", id: "select-safe", target: self, action: #selector(selectSafe)),
            SegmentButton("Nada", id: "select-none", target: self, action: #selector(selectNone)),
        ]
        shortcuts = ShortcutBar(frame: NSRect(x: 0, y: 112, width: width, height: 52), segments: segments)
        footer = FooterView(frame: NSRect(x: 0, y: 500, width: width, height: 60), target: self, clean: #selector(askToClean))

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        column.width = width
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.floatsGroupRows = true
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        scroll.frame = NSRect(x: 0, y: 164, width: width, height: 336)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)

        for band in [header!, summary!, shortcuts!, scroll, footer!] as [NSView] { root.addSubview(band) }
        preferredContentSize = Self.size
        view = root
        reload()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        installBackdrop()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        installBackdrop()
        if !scroll.isHidden { view.window?.makeFirstResponder(table) }
    }

    /// The surface colour behind the content and the arrow: one layer in
    /// the popover's frame view, just under the content view.
    private func installBackdrop() {
        guard let content = view.window?.contentView, let frameView = content.superview,
              !frameView.subviews.contains(where: { $0 is SurfaceBackdrop }) else { return }
        frameView.addSubview(SurfaceBackdrop(frame: frameView.bounds), positioned: .below, relativeTo: content)
    }

    /// Esc: leave the question being asked, or close the popover.
    override func cancelOperation(_ sender: Any?) {
        if pending != nil { cancelPending() } else { app.closePopover() }
    }

    // MARK: - State

    /// Reads the findings again and shows whatever screen the app's state calls for.
    func reload() {
        snapshot = app.loadSnapshot()
        staleDays = Env.loadConfig().staleDays
        // A question was about data that has just been replaced.
        if case .clean = pending { pending = nil }
        if case let .risky(item) = pending, snapshot?.item(id: item.id) == nil { pending = nil }
        buildRows()
        table.reloadData()
        let space = Scanner.volumeSpace()
        summary.content = .init(safe: snapshot.map { $0.reclaimable($0.safeIDs) } ?? 0, free: space.free, total: space.total)
        updateHeader()
        updateSelectionViews()
        showBody()
    }

    /// A progress line arrived; nothing else changed.
    func activityChanged() {
        guard isViewLoaded else { return }
        updateHeader()
        if app.activity.isCleaning {
            if paneIsCleaning { updateCleaningPane() } else { showBody() }
        } else if snapshot == nil, case let .scanning(done, total) = app.activity {
            // The first scan's own screen.
            pane?.progress = total > 0 ? Double(done) / Double(total) : 0
        }
        footer.cleanButton.isEnabled = canClean
    }

    private func buildRows() {
        rows = []
        guard let snapshot else { return }
        var index = 0
        let items = snapshot.items
        while index < items.count {
            let name = items[index].group
            var end = index
            while end < items.count, items[end].group == name { end += 1 }
            let group = items[index..<end]
            let selectable = group.filter { !$0.isRisky }.map(\.id)
            rows.append(.group(name: name, selectable: selectable, total: snapshot.reclaimable(group.map(\.id))))
            rows += group.map(Row.item)
            index = end
        }
    }

    private func updateHeader() {
        var status = ""
        var progress: Double?
        var tip: String?
        switch app.activity {
        case let .scanning(done, total):
            status = total > 0 ? "Varrendo… \(done) de \(total)" : "Varrendo…"
            // Over older findings, a thin bar; the first scan has its own screen.
            if snapshot != nil { progress = total > 0 ? Double(done) / Double(total) : 0 }
            if let summary = app.summary { tip = "A lista abaixo é da varredura de \(Fmt.elapsed(since: summary.finishedAt))." }
        case .verifying, .deleting:
            status = "Limpando…"
        case .idle:
            if let summary = app.summary {
                status = sentenceCase(Fmt.elapsed(since: summary.finishedAt))
                tip = "Varredura de " + DateFormatter.localizedString(from: summary.finishedAt, dateStyle: .short, timeStyle: .short)
                    + " · " + Fmt.count(summary.count, "item", "itens")
            }
        }
        header.statusIsProblem = app.scanFailed && app.activity == .idle
        if header.statusIsProblem {
            status = "A varredura falhou"
            tip = "A última varredura falhou." + (tip.map { " " + $0 } ?? "")
        }
        header.status = status
        header.toolTip = tip
        header.progress = progress
        header.refreshButton.isEnabled = app.activity == .idle
    }

    // MARK: - Selection

    private func isImplied(_ item: Item) -> Bool {
        item.parentID.map(app.selection.contains) ?? false
    }

    /// What would be cleaned: ticked items, minus those inside a ticked worktree.
    private var effective: [Item] {
        snapshot?.items.filter { app.selection.contains($0.id) && !isImplied($0) } ?? []
    }

    private var canClean: Bool {
        !effective.isEmpty && !app.activity.isCleaning
    }

    /// The shortcut the selection is exactly equal to, if any.
    private var matchingShortcut: Int? {
        guard let snapshot, !snapshot.items.isEmpty else { return nil }
        if app.selection.isEmpty { return 2 }
        if app.selection == Set(snapshot.suggestedIDs) { return 0 }
        if app.selection == Set(snapshot.safeIDs) { return 1 }
        return nil
    }

    private func updateSelectionViews() {
        let chosen = effective
        if let snapshot, !snapshot.items.isEmpty {
            footer.total = chosen.isEmpty ? "" : Fmt.bytes(snapshot.reclaimable(chosen.map(\.id)))
            footer.count = chosen.isEmpty ? "Nada selecionado" : Fmt.count(chosen.count, "item selecionado", "itens selecionados")
            let segments = shortcuts.segments
            segments[0].toolTip = "\(Fmt.bytes(snapshot.reclaimable(snapshot.suggestedIDs))) · "
                + "Sem risco e parados há \(staleDays) dias ou mais. É a seleção inicial."
            segments[1].toolTip = "\(Fmt.bytes(snapshot.reclaimable(snapshot.safeIDs))) · "
                + "Tudo o que pode ser baixado ou refeito, mesmo o que foi usado há pouco. É o número da barra de menus."
            segments[2].toolTip = "Desmarca tudo"
        } else {
            footer.total = ""
            footer.count = ""
        }
        shortcuts.choose(matchingShortcut)
        footer.cleanButton.isEnabled = canClean
    }

    private func selectionChanged(customized: Bool = true) {
        app.selectionCustomized = customized
        app.acknowledged.formIntersection(app.selection)
        refreshVisibleRows()
        updateSelectionViews()
    }

    @objc private func selectSuggested() {
        app.selection = Set(snapshot?.suggestedIDs ?? [])
        selectionChanged(customized: false)
    }

    @objc private func selectSafe() {
        app.selection = Set(snapshot?.safeIDs ?? [])
        selectionChanged()
    }

    @objc private func selectNone() {
        app.selection = []
        selectionChanged()
    }

    private func toggle(_ item: Item) {
        if app.selection.contains(item.id) {
            app.selection.remove(item.id)
        } else {
            switch item.risk {
            case .blocked:
                return
            case .caution:
                // Never ticked by one click: the reasons are shown and have to be accepted.
                pending = .risky(item)
                showBody()
                return
            case .safe:
                app.selection.insert(item.id)
            }
        }
        selectionChanged()
    }

    /// The group box ticks every safe item of the group, or clears the whole group.
    private func toggleGroup(named name: String, selectable: [String]) {
        if !selectable.isEmpty, selectable.allSatisfy(app.selection.contains) {
            for item in snapshot?.items ?? [] where item.group == name { app.selection.remove(item.id) }
        } else {
            app.selection.formUnion(selectable)
        }
        selectionChanged()
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .group = rows[row] { return 32 }
        return 44
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    /// Rows are their own row views; there are no cell views.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { nil }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view: RowView
        switch rows[row] {
        case .group: view = tableView.makeView(withIdentifier: GroupRow.reuse, owner: nil) as? GroupRow ?? GroupRow()
        case .item: view = tableView.makeView(withIdentifier: ItemRow.reuse, owner: nil) as? ItemRow ?? ItemRow()
        }
        configure(view, row: row)
        return view
    }

    private func configure(_ view: NSTableRowView, row: Int) {
        guard row >= 0, row < rows.count else { return }
        switch rows[row] {
        case let .group(name, selectable, total):
            guard let cell = view as? GroupRow else { return }
            let chosen = selectable.filter(app.selection.contains).count
            let state: NSControl.StateValue = chosen == 0 ? .off : (chosen == selectable.count ? .on : .mixed)
            cell.configure(name: name, total: total > 0 ? Fmt.bytes(total) : "", state: state, enabled: !selectable.isEmpty)
            cell.onToggle = { [weak self] in self?.toggleGroup(named: name, selectable: selectable) }
        case let .item(item):
            guard let cell = view as? ItemRow else { return }
            let implied = isImplied(item)
            cell.configure(item: item, checked: app.selection.contains(item.id) || implied, implied: implied)
            cell.onToggle = { [weak self] in self?.toggle(item) }
            cell.onReveal = { [weak self] in self?.reveal(item) }
            cell.onCopyPath = {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
        }
    }

    /// Ticks changed: the rows on screen draw again; nothing is rebuilt.
    private func refreshVisibleRows() {
        table.enumerateAvailableRowViews { [weak self] view, row in self?.configure(view, row: row) }
    }

    private func reveal(_ item: Item) {
        guard FileManager.default.fileExists(atPath: item.path) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
    }

    @objc private func showMenu(_ sender: NSButton) {
        app.makeMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: - Screens

    /// Shows the list, or the pane that replaces it.
    private func showBody() {
        paneIsCleaning = false
        let shown = fillPane()
        let showsList = !shown
        if showsList, let pane {
            pane.removeFromSuperview()
            self.pane = nil
        }
        summary.isHidden = !showsList
        shortcuts.isHidden = !showsList
        scroll.isHidden = !showsList
        header.showsDivider = !showsList
        footer.compact = !showsList
        footer.cleanButton.isEnabled = canClean
        if showsList, let window = view.window, window.firstResponder == nil || window.firstResponder === window {
            window.makeFirstResponder(table)
        }
    }

    /// The pane, made when first needed.
    private func paneView() -> PaneView {
        if let pane { return pane }
        let made = PaneView(frame: NSRect(x: 0, y: 48, width: Self.size.width, height: 452))
        view.addSubview(made)
        pane = made
        return made
    }

    /// Puts the right content in the pane; false when the list is what should show.
    private func fillPane() -> Bool {
        if app.activity.isCleaning {
            let state = cleaningLines()
            paneView().show(symbol: .glyph(Glyphs.paneTrash, .systemRed), title: "Limpando…",
                            lines: state.lines, progress: state.progress, buttons: [])
            paneIsCleaning = true
        } else if let result = app.lastClean {
            showResult(result)
        } else if let error = app.cleanError {
            paneView().show(symbol: .image(Glyphs.paneWarning), title: "A limpeza não terminou",
                            lines: [.init(text: error)],
                            buttons: [button("OK", id: "done", style: .primary, action: #selector(dismissResult), escape: true)])
        } else if let pending {
            showQuestion(pending)
        } else if snapshot == nil {
            if case let .scanning(done, total) = app.activity {
                paneView().show(symbol: .glyph(Glyphs.paneScan, Theme.brand), title: "Primeira varredura em andamento",
                                lines: [.init(text: "O WorkClean está medindo worktrees, node_modules e caches."),
                                        .init(text: "Na pasta pessoal inteira isso leva cerca de um minuto."),
                                        .init(text: "Pode fechar esta janela.")],
                                progress: total > 0 ? Double(done) / Double(total) : 0, buttons: [])
            } else {
                paneView().show(symbol: .glyph(Glyphs.paneSearch, Theme.brand), title: "Ainda não há varredura",
                                lines: [.init(text: "Nada é apagado ao varrer: o disco só é lido.")],
                                buttons: [button("Varrer agora", id: "scan", style: .primary, action: #selector(scanNow))])
            }
        } else if rows.isEmpty {
            paneView().show(symbol: .glyph(Glyphs.paneDone, .systemGreen), title: "Nada para limpar",
                            lines: [.init(text: "Nenhuma worktree, node_modules ou cache ocupando espaço"),
                                    .init(text: "nas pastas varridas.")],
                            buttons: [])
        } else {
            return false
        }
        return true
    }

    private func cleaningLines() -> (lines: [PaneView.Line], progress: Double) {
        switch app.activity {
        case let .verifying(done, total):
            return ([.init(text: "Conferindo de novo o que foi selecionado antes de apagar…")],
                    total > 0 ? Double(done) / Double(total) : 0)
        case let .deleting(index, count, path):
            return ([.init(text: "Apagando \(index) de \(count)"), .init(text: Fmt.tilde(path), path: true)],
                    Double(index - 1) / Double(max(count, 1)))
        case .idle, .scanning:
            return ([], 0)
        }
    }

    private func updateCleaningPane() {
        let state = cleaningLines()
        pane?.update(lines: state.lines, progress: state.progress)
    }

    private func button(_ title: String, id: String, style: FlatButton.Style, action: Selector,
                        escape: Bool = false) -> FlatButton {
        let button = FlatButton(title, id: id, style: style, target: self, action: action)
        if escape { button.keyEquivalent = "\u{1b}" }
        return button
    }

    private func showQuestion(_ pending: Pending) {
        let cancel = button("Cancelar", id: "cancel", style: .secondary, action: #selector(cancelPending), escape: true)
        switch pending {
        case let .risky(item):
            var lines: [PaneView.Line] = [.init(text: Fmt.tilde(item.path), path: true)]
            lines += Self.lossLines(item).map { .init(text: $0, risky: true) }
            lines.append(.init(text: "Marcar este item ainda não apaga nada."))
            lines.append(.init(text: "A limpeza vai pedir confirmação."))
            paneView().show(symbol: .image(Glyphs.paneWarning), title: "Marcar “\(item.title)” mesmo assim?", lines: lines,
                            buttons: [cancel, button("Marcar mesmo assim", id: "confirm", style: .secondary,
                                                     action: #selector(confirmPending))])
        case let .clean(request, total):
            paneView().show(symbol: .glyph(Glyphs.paneTrash, .systemRed),
                            title: "Apagar \(Fmt.count(request.targets.count, "item", "itens")) e liberar cerca de \(Fmt.bytes(total))?",
                            lines: confirmationLines(request),
                            buttons: [cancel, button("Apagar em definitivo", id: "confirm", style: .destructive,
                                                     action: #selector(confirmPending))])
        }
    }

    /// What marking a risky worktree puts at stake, as short sentences:
    /// "Há 1 arquivo alterado que pode ser perdido."
    static func lossLines(_ item: Item) -> [String] {
        let (counted, other) = lossReasons(item)
        var lines: [String] = []
        if !counted.isEmpty {
            let single = counted.count == 1 && counted[0].hasPrefix("1 ")
            lines.append("Há \(list(counted)) que \(single ? "pode ser perdido" : "podem ser perdidos").")
        }
        lines += other.map { sentenceCase($0) + "." }
        if lines.isEmpty { lines.append("Há trabalho que pode ser perdido.") }
        return lines
    }

    /// The notes that say what would be lost: those with a number ("1 arquivo
    /// alterado"), and those that say it could not be checked.
    private static func lossReasons(_ item: Item) -> (counted: [String], other: [String]) {
        let lossy = ["arquivo alterado", "arquivos alterados", "arquivo não rastreado", "arquivos não rastreados",
                     "só nesta branch local", "que nenhuma branch guarda"]
        let unknown = ["estado desconhecido", "commits não verificados", "contém submódulos"]
        let counted = item.notes.filter { note in lossy.contains { note.hasSuffix($0) } }
        let other = item.notes.filter { note in unknown.contains { note.hasPrefix($0) } }
        return (counted, other)
    }

    /// "a", "a e b", "a, b e c".
    private static func list(_ parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " e " + parts[parts.count - 1]
    }

    /// Everything the owner has to know before agreeing to a cleaning, short.
    private func confirmationLines(_ request: CleanRequest) -> [PaneView.Line] {
        var lines: [PaneView.Line] = [.init(text: "A exclusão é permanente. Nada vai para a Lixeira.")]
        let worktrees = request.targets.filter { $0.kind == .worktree }
        let risky = worktrees.filter { request.risky.contains($0.id) }
        if !risky.isEmpty {
            if risky.count == 1, let item = snapshot?.item(id: risky[0].id) {
                lines.append(.init(text: "A worktree “\(item.title)” tem trabalho não salvo.", risky: true))
                let (counted, other) = Self.lossReasons(item)
                if counted.count == 1, counted[0].hasPrefix("1 ") {
                    lines.append(.init(text: "O " + counted[0].dropFirst(2) + " será perdido."))
                } else if !counted.isEmpty {
                    lines.append(.init(text: sentenceCase(Self.list(counted)) + " serão perdidos."))
                } else {
                    lines.append(.init(text: (other.first.map { sentenceCase($0) + ": " } ?? "") + "o que não estiver salvo será perdido."))
                }
            } else {
                var names = risky.prefix(2).map { "“\($0.title)”" }.joined(separator: ", ")
                if risky.count > 2 { names += " e mais \(risky.count - 2)" }
                lines.append(.init(text: "\(risky.count) worktrees têm trabalho não salvo: \(names).", risky: true))
                lines.append(.init(text: "Esse trabalho será perdido."))
            }
        }
        if !worktrees.isEmpty {
            lines.append(.init(text: (worktrees.count == 1 ? "A worktree sai" : "As worktrees saem")
                + " com tudo, inclusive arquivos ignorados (.env, builds)."))
            lines.append(.init(text: "As branches continuam no repositório."))
        }
        lines.append(.init(text: "Os itens serão verificados antes da exclusão; o que mudou fica de fora."))
        return lines
    }

    private func showResult(_ result: CleanResult) {
        let cleaned = result.outcomes.filter(\.ok)
        let failures = result.failures
        var lines: [PaneView.Line] = [
            .init(text: cleaned.isEmpty ? "Nenhum item foi apagado." : Fmt.count(cleaned.count, "item apagado", "itens apagados") + "."),
        ]
        if !failures.isEmpty {
            lines.append(.init(text: Fmt.count(failures.count, "item não foi apagado:", "itens não foram apagados:"), risky: true))
            for failure in failures.prefix(3) {
                lines.append(.init(text: "\(failure.title): \(failure.message ?? "falhou")"))
            }
            if failures.count > 3 { lines.append(.init(text: "e mais \(failures.count - 3)")) }
        }
        let measured = result.volumeFreeAfter - result.volumeFreeBefore
        lines.append(.init(text: "Espaço livre: \(Fmt.bytes(result.volumeFreeBefore)) → \(Fmt.bytes(result.volumeFreeAfter))"
            + (measured > 0 ? " (+\(Fmt.bytes(measured)) medidos)." : ".")))
        lines.append(.init(text: "A medida inclui outros usos do disco e fica menor enquanto snapshots do Time Machine seguram os arquivos."))
        let title = cleaned.isEmpty ? "Nada foi apagado" : "Liberados \(Fmt.bytes(result.freedBytes))"
        let symbol: PaneView.Symbol = failures.isEmpty ? .glyph(Glyphs.paneSuccess, .systemGreen) : .image(Glyphs.paneWarning)
        paneView().show(symbol: symbol, title: title, lines: lines,
                        buttons: [button("OK", id: "done", style: .primary, action: #selector(dismissResult), escape: true)])
    }

    // MARK: - Actions

    @objc private func scanNow() { app.scanNow() }

    @objc private func dismissResult() { app.dismissCleanResult() }

    @objc private func askToClean() {
        guard let snapshot, canClean else { return }
        let chosen = effective
        let request = CleanRequest(
            targets: chosen.map { .init(id: $0.id, kind: $0.kind, title: $0.title, path: $0.path) },
            risky: chosen.filter { $0.isRisky && app.acknowledged.contains($0.id) }.map(\.id))
        pending = .clean(request, total: snapshot.reclaimable(chosen.map(\.id)))
        showBody()
    }

    @objc private func cancelPending() {
        pending = nil
        refreshVisibleRows()
        showBody()
    }

    @objc private func confirmPending() {
        guard let pending else { return }
        self.pending = nil
        switch pending {
        case let .risky(item):
            app.selection.insert(item.id)
            app.acknowledged.insert(item.id)
            app.selectionCustomized = true
            refreshVisibleRows()
            updateSelectionViews()
            showBody()
        case let .clean(request, _):
            app.startClean(request)
        }
    }

    // MARK: - Self-test support

    /// The control with this identifier, wherever it is in the popover.
    func control(_ id: String) -> NSButton? {
        func find(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.identifier?.rawValue == id, !button.isHiddenOrHasHiddenAncestor {
                return button
            }
            for subview in view.subviews {
                if let found = find(in: subview) { return found }
            }
            return nil
        }
        return find(in: view)
    }

    /// The tick box of the group with this name, or of the item whose id
    /// ends with it; `deps|/folder` also fixes how the id starts.
    func row(matching pattern: String) -> RowView? {
        let parts = pattern.split(separator: "|", maxSplits: 1).map(String.init)
        let (prefix, suffix) = parts.count == 2 ? (parts[0], parts[1]) : ("", pattern)
        guard let row = rows.firstIndex(where: {
            switch $0 {
            case let .group(name, _, _): return name == pattern
            case let .item(item): return item.id.hasPrefix(prefix) && item.id.hasSuffix(suffix)
            }
        }) else { return nil }
        table.scrollRowToVisible(row)
        table.layoutSubtreeIfNeeded()
        return table.rowView(atRow: row, makeIfNecessary: true) as? RowView
    }

    /// What is on screen, as plain data.
    func describe() -> [String: Any] {
        var listed: [[String: Any]] = []
        for (index, row) in rows.enumerated() {
            switch row {
            case let .group(name, selectable, total):
                var entry: [String: Any] = ["group": name, "selectable": selectable.count, "total": Fmt.bytes(total)]
                if let cell = table.rowView(atRow: index, makeIfNecessary: false) as? GroupRow {
                    entry["checkbox"] = ["state": cell.state.rawValue, "enabled": cell.isEnabled]
                }
                listed.append(entry)
            case let .item(item):
                let implied = isImplied(item)
                var entry: [String: Any] = [
                    "id": item.id, "title": item.title, "risk": item.risk.rawValue,
                    "selected": app.selection.contains(item.id), "implied": implied,
                    "suggested": item.suggested, "size": Fmt.bytes(item.reclaimBytes), "notes": item.notes,
                ]
                let texts = ItemRow.texts(item, implied: implied)
                entry["shownTitle"] = texts.0
                entry["detail"] = texts.1
                if let cell = table.rowView(atRow: index, makeIfNecessary: false) as? ItemRow {
                    entry["checkbox"] = ["on": cell.state == .on, "enabled": cell.isEnabled]
                }
                listed.append(entry)
            }
        }
        var paneTexts: [String] = []
        if let pane {
            paneTexts = [pane.title] + pane.lines.map { $0.risky ? "!" + $0.text : $0.text } + pane.buttons.map { "[" + $0.title + "]" }
        }
        let segments = shortcuts.segments
        return [
            "status": header.status, "disk": summary.volumeText, "safe": summary.safeText, "selected": footer.line,
            "cleanEnabled": footer.cleanButton.isEnabled && !footer.cleanButton.isHiddenOrHasHiddenAncestor,
            "tableVisible": !scroll.isHidden, "rows": listed, "pane": paneTexts,
            "buttons": segments.map(\.title),
            "shortcut": segments.first(where: \.isChosen)?.title ?? "",
        ]
    }
}
