import AppKit
import WorkCleanCore

/// The window under the menu bar icon: the findings as a table (only the
/// visible rows have views), and the confirmation, progress and result
/// screens that take the table's place. Created when the popover opens and
/// released when it closes.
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

    private unowned let app: AppController
    private var snapshot: ScanSnapshot?
    private var rows: [Row] = []
    private var pending: Pending?
    private var staleDays = 14

    private let statusLabel = Views.label("", size: 12, color: .secondaryLabelColor)
    private let freeLabel = Views.label("", size: 11, color: .tertiaryLabelColor)
    private let progressBar = NSProgressIndicator()
    private let selectBar = NSStackView()
    private let suggestedButton = Views.smallButton("Sugeridos", id: "select-suggested")
    private let safeButton = Views.smallButton("Tudo sem risco", id: "select-safe")
    private let noneButton = Views.smallButton("Nada", id: "select-none")
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let body = NSView()
    private var pane: NSView?
    private var paneDetail: NSTextField?
    private var paneProgress: NSProgressIndicator?
    private let selectedLabel = Views.label("", size: 12, color: .labelColor)
    private let cleanButton = NSButton(title: "Limpar…", target: nil, action: nil)
    private let menuButton = NSButton()

    init(app: AppController) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Views

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 560))

        let title = Views.label("WorkClean", size: 14, weight: .semibold)
        let titleRow = NSStackView(views: [title, NSView(), freeLabel])
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.preferredMaxLayoutWidth = 470
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.controlSize = .small
        progressBar.isHidden = true
        let header = NSStackView(views: [titleRow, statusLabel, progressBar])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        header.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 8, right: 14)

        for (button, action) in [(suggestedButton, #selector(selectSuggested)), (safeButton, #selector(selectSafe)),
                                 (noneButton, #selector(selectNone))] {
            button.target = self
            button.action = action
        }
        selectBar.setViews([Views.label("Marcar:", size: 11, color: .secondaryLabelColor),
                            suggestedButton, safeButton, noneButton], in: .leading)
        selectBar.spacing = 6
        selectBar.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 8, right: 14)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .fullWidth
        table.selectionHighlightStyle = .none
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.floatsGroupRows = true
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        scroll.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(scroll)
        Views.pin(scroll, to: body)

        cleanButton.identifier = NSUserInterfaceItemIdentifier("clean")
        cleanButton.target = self
        cleanButton.action = #selector(askToClean)
        cleanButton.bezelStyle = .rounded
        menuButton.identifier = NSUserInterfaceItemIdentifier("menu")
        menuButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Mais opções")
        menuButton.isBordered = false
        menuButton.target = self
        menuButton.action = #selector(showMenu(_:))
        menuButton.toolTip = "Varrer agora, abrir ao iniciar a sessão, instalar o comando, sair"
        selectedLabel.lineBreakMode = .byTruncatingTail
        selectedLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [selectedLabel, NSView(), menuButton, cleanButton])
        footer.spacing = 10
        footer.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 12, right: 14)

        let stack = NSStackView(views: [header, selectBar, Views.separator(), body, Views.separator(), footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        Views.pin(stack, to: root)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        titleRow.widthAnchor.constraint(equalTo: header.widthAnchor, constant: -28).isActive = true
        progressBar.widthAnchor.constraint(equalTo: header.widthAnchor, constant: -28).isActive = true
        body.setContentHuggingPriority(.defaultLow, for: .vertical)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 500),
            root.heightAnchor.constraint(equalToConstant: 560),
        ])
        view = root
        reload()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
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
        freeLabel.stringValue = space.total > 0 ? "Disco: \(Fmt.bytes(space.free)) livres de \(Fmt.bytes(space.total))" : ""
        updateHeader()
        updateSelectionViews()
        showBody()
    }

    /// A progress line arrived; nothing else changed.
    func activityChanged() {
        guard isViewLoaded else { return }
        updateHeader()
        if app.activity.isCleaning {
            if pane == nil || paneProgress == nil { showBody() } else { updateCleaningPane() }
        }
        cleanButton.isEnabled = canClean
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
            rows.append(.group(name: name, selectable: selectable, total: snapshot.reclaimable(selectable)))
            rows += group.map(Row.item)
            index = end
        }
    }

    private func updateHeader() {
        var text: String
        var progress: Double?
        switch app.activity {
        case let .scanning(done, total):
            text = total > 0 ? "Varrendo o disco… \(done) de \(total)" : "Varrendo o disco… procurando repositórios e projetos"
            if let summary = app.summary { text += " · abaixo, a varredura de \(Fmt.elapsed(since: summary.finishedAt))" }
            progress = total > 0 ? Double(done) / Double(total) : 0
        case .verifying, .deleting:
            text = "Limpando…"
        case .idle:
            if let summary = app.summary {
                text = "Varredura de \(Fmt.elapsed(since: summary.finishedAt)) · "
                    + Fmt.count(summary.count, "item", "itens")
                    + " · até \(Fmt.bytes(summary.safeBytes)) podem ser liberados sem risco"
            } else {
                text = "Ainda não há varredura."
            }
            if app.scanFailed { text = "A última varredura falhou. " + text }
        }
        statusLabel.stringValue = text
        progressBar.isHidden = progress == nil
        progressBar.doubleValue = (progress ?? 0) * 100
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

    private func updateSelectionViews() {
        let chosen = effective
        if let snapshot, !snapshot.items.isEmpty {
            selectedLabel.stringValue = chosen.isEmpty
                ? "Nada selecionado"
                : "Selecionado: \(Fmt.bytes(snapshot.reclaimable(chosen.map(\.id)))) · " + Fmt.count(chosen.count, "item", "itens")
            suggestedButton.title = "Sugeridos · \(Fmt.bytes(snapshot.reclaimable(snapshot.suggestedIDs)))"
            safeButton.title = "Tudo sem risco · \(Fmt.bytes(snapshot.reclaimable(snapshot.safeIDs)))"
            suggestedButton.toolTip = "Sem risco e parados há \(staleDays) dias ou mais. É a seleção inicial."
            safeButton.toolTip = "Tudo o que pode ser baixado ou refeito, mesmo o que foi usado há pouco. É o número da barra de menus."
        } else {
            selectedLabel.stringValue = ""
        }
        cleanButton.isEnabled = canClean
    }

    private func selectionChanged(customized: Bool = true) {
        app.selectionCustomized = customized
        app.acknowledged.formIntersection(app.selection)
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<rows.count), columnIndexes: IndexSet(integer: 0))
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
        if case .group = rows[row] { return 28 }
        return 40
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .group(name, selectable, total):
            let cell = tableView.makeView(withIdentifier: GroupCell.reuse, owner: nil) as? GroupCell ?? GroupCell()
            let chosen = selectable.filter(app.selection.contains).count
            let state: NSControl.StateValue = chosen == 0 ? .off : (chosen == selectable.count ? .on : .mixed)
            cell.configure(name: name, total: total > 0 ? Fmt.bytes(total) : "", state: state, enabled: !selectable.isEmpty)
            cell.onToggle = { [weak self] in self?.toggleGroup(named: name, selectable: selectable) }
            return cell
        case let .item(item):
            let cell = tableView.makeView(withIdentifier: ItemCell.reuse, owner: nil) as? ItemCell ?? ItemCell()
            let implied = isImplied(item)
            cell.configure(item: item, checked: app.selection.contains(item.id) || implied, implied: implied)
            cell.onToggle = { [weak self] in self?.toggle(item) }
            cell.onReveal = { [weak self] in self?.reveal(item) }
            cell.onCopyPath = {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
            return cell
        }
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

    /// Shows the table or the screen that replaces it.
    private func showBody() {
        pane?.removeFromSuperview()
        pane = nil
        paneDetail = nil
        paneProgress = nil

        var replacement: NSView?
        if app.activity.isCleaning {
            let built = Views.pane(symbol: "trash", title: "Limpando…", text: " ", progress: true, buttons: [])
            paneDetail = built.text
            paneProgress = built.progress
            replacement = built.view
        } else if let result = app.lastClean {
            replacement = resultPane(result)
        } else if let error = app.cleanError {
            replacement = Views.pane(symbol: "exclamationmark.triangle", title: "A limpeza não terminou", text: error,
                                     buttons: [button("OK", id: "done", action: #selector(dismissResult), escape: true)]).view
        } else if let pending {
            replacement = questionPane(pending)
        } else if snapshot == nil {
            replacement = app.activity.isScanning
                ? Views.pane(symbol: "arrow.triangle.2.circlepath", title: "Primeira varredura em andamento",
                             text: "O WorkClean está medindo worktrees, pastas node_modules e caches. "
                                 + "Na pasta pessoal inteira isso leva cerca de um minuto; pode fechar esta janela.",
                             buttons: []).view
                : Views.pane(symbol: "magnifyingglass", title: "Ainda não há varredura",
                             text: "Nada é apagado ao varrer: o disco só é lido.",
                             buttons: [button("Varrer agora", id: "scan", action: #selector(scanNow))]).view
        } else if rows.isEmpty {
            replacement = Views.pane(symbol: "checkmark.circle", title: "Nada para limpar",
                                     text: "Nenhuma worktree, node_modules ou cache ocupando espaço nas pastas varridas.",
                                     buttons: []).view
        }

        let showsTable = replacement == nil
        scroll.isHidden = !showsTable
        selectBar.isHidden = !showsTable
        if let replacement {
            replacement.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(replacement)
            Views.pin(replacement, to: body)
            pane = replacement
            if app.activity.isCleaning { updateCleaningPane() }
        }
        cleanButton.isEnabled = canClean && showsTable
    }

    private func updateCleaningPane() {
        switch app.activity {
        case let .verifying(done, total):
            paneDetail?.stringValue = "Conferindo de novo o que foi selecionado antes de apagar…"
            paneProgress?.doubleValue = total > 0 ? Double(done) / Double(total) * 100 : 0
        case let .deleting(index, count, path):
            paneDetail?.stringValue = "Apagando \(index) de \(count): \(path)"
            paneProgress?.doubleValue = Double(index - 1) / Double(max(count, 1)) * 100
        case .idle, .scanning:
            break
        }
    }

    private func button(_ title: String, id: String, action: Selector, escape: Bool = false, destructive: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.bezelStyle = .rounded
        if escape { button.keyEquivalent = "\u{1b}" }
        if destructive {
            button.hasDestructiveAction = true
            button.bezelColor = .systemRed
        }
        return button
    }

    private func questionPane(_ pending: Pending) -> NSView {
        let cancel = button("Cancelar", id: "cancel", action: #selector(cancelPending), escape: true)
        switch pending {
        case let .risky(item):
            let text = "\(Fmt.tilde(item.path))\n\n"
                + "Esta worktree tem trabalho que não está guardado em nenhum outro lugar:\n"
                + item.notes.map { "• " + $0 }.joined(separator: "\n")
                + "\n\nSe ela for limpa, isso se perde em definitivo. Marcar aqui ainda não apaga nada: "
                + "a limpeza pede confirmação depois."
            return Views.pane(symbol: "exclamationmark.triangle.fill", tint: .systemOrange,
                              title: "Marcar “\(item.title)” mesmo assim?", text: text,
                              buttons: [cancel, button("Marcar mesmo assim", id: "confirm", action: #selector(confirmPending))]).view
        case let .clean(request, total):
            return Views.pane(symbol: "trash.fill", tint: .systemRed,
                              title: "Apagar \(Fmt.count(request.targets.count, "item", "itens")) e liberar cerca de \(Fmt.bytes(total))?",
                              text: confirmationText(request),
                              buttons: [cancel, button("Apagar em definitivo", id: "confirm", action: #selector(confirmPending),
                                                       destructive: true)]).view
        }
    }

    /// Everything the owner has to know before agreeing to a cleaning.
    private func confirmationText(_ request: CleanRequest) -> String {
        var lines = ["A exclusão é permanente: nada vai para a Lixeira."]
        let worktrees = request.targets.filter { $0.kind == .worktree }
        if !worktrees.isEmpty {
            lines.append(Fmt.count(worktrees.count, "worktree é removida", "worktrees são removidas")
                + " pelo git com tudo o que há na pasta, inclusive os arquivos que o git ignora "
                + "(.env, builds, node_modules). As branches continuam no repositório.")
        }
        let risky = worktrees.filter { request.risky.contains($0.id) }
        if !risky.isEmpty {
            var names = risky.prefix(3).map { "“\($0.title)”" }.joined(separator: ", ")
            if risky.count > 3 { names += " e mais \(risky.count - 3)" }
            lines.append("ATENÇÃO: " + Fmt.count(risky.count, "worktree tem", "worktrees têm")
                + " trabalho não salvo que será perdido: \(names).")
        }
        var check = "Cada item é conferido de novo antes de ser apagado; o que tiver mudado"
        if let summary = app.summary { check += " desde a varredura (\(Fmt.elapsed(since: summary.finishedAt)))" }
        lines.append(check + " fica de fora e aparece no resultado.")
        return lines.joined(separator: "\n\n")
    }

    private func resultPane(_ result: CleanResult) -> NSView {
        let cleaned = result.outcomes.filter(\.ok)
        let failures = result.failures
        var lines: [String] = []
        if cleaned.isEmpty {
            lines.append("Nenhum item foi apagado.")
        } else {
            lines.append(Fmt.count(cleaned.count, "item apagado", "itens apagados") + ".")
        }
        let measured = result.volumeFreeAfter - result.volumeFreeBefore
        lines.append("Espaço livre no disco: \(Fmt.bytes(result.volumeFreeBefore)) → \(Fmt.bytes(result.volumeFreeAfter))"
            + (measured > 0 ? " (+\(Fmt.bytes(measured)) medidos)" : "")
            + ". A medida inclui o que mais usou o disco nesse tempo, e fica menor enquanto snapshots do Time Machine seguram os arquivos.")
        if !failures.isEmpty {
            var text = Fmt.count(failures.count, "item não foi apagado", "itens não foram apagados") + ":"
            for failure in failures.prefix(6) {
                text += "\n• \(failure.title) — \(failure.message ?? "falhou")"
            }
            if failures.count > 6 { text += "\n• e mais \(failures.count - 6)" }
            lines.append(text)
        }
        let title = cleaned.isEmpty ? "Nada foi apagado" : "Liberados \(Fmt.bytes(result.freedBytes))"
        return Views.pane(symbol: failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                          tint: failures.isEmpty ? .systemGreen : .systemOrange,
                          title: title, text: lines.joined(separator: "\n\n"),
                          buttons: [button("OK", id: "done", action: #selector(dismissResult), escape: true)]).view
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
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<rows.count), columnIndexes: IndexSet(integer: 0))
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
            table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<rows.count), columnIndexes: IndexSet(integer: 0))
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
        return table.view(atColumn: 0, row: row, makeIfNecessary: true) as? RowView
    }

    /// What is on screen, as plain data.
    func describe() -> [String: Any] {
        var listed: [[String: Any]] = []
        for (index, row) in rows.enumerated() {
            switch row {
            case let .group(name, selectable, total):
                listed.append(["group": name, "selectable": selectable.count, "total": Fmt.bytes(total)])
            case let .item(item):
                var entry: [String: Any] = [
                    "id": item.id, "title": item.title, "risk": item.risk.rawValue,
                    "selected": app.selection.contains(item.id), "implied": isImplied(item),
                    "suggested": item.suggested, "size": Fmt.bytes(item.reclaimBytes), "notes": item.notes,
                ]
                if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ItemCell {
                    entry["checkbox"] = ["on": cell.state == .on, "enabled": cell.isEnabled]
                    entry["detail"] = cell.detailText
                }
                listed.append(entry)
            }
        }
        var texts: [String] = []
        func collect(_ view: NSView) {
            if let field = view as? NSTextField, !field.stringValue.isEmpty { texts.append(field.stringValue) }
            if let button = view as? NSButton, !button.title.isEmpty { texts.append("[" + button.title + "]") }
            view.subviews.forEach(collect)
        }
        if let pane { collect(pane) }
        return [
            "status": statusLabel.stringValue, "disk": freeLabel.stringValue, "selected": selectedLabel.stringValue,
            "cleanEnabled": cleanButton.isEnabled, "tableVisible": !scroll.isHidden, "rows": listed, "pane": texts,
            "buttons": [suggestedButton.title, safeButton.title, noneButton.title],
        ]
    }
}
