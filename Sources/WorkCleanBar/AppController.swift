import AppKit
import ServiceManagement
import WorkCleanCore

/// Owns the status item and everything that outlives the popover: what is
/// running, the figures shown in the menu bar, the selection and the timer.
/// The findings themselves are read from disk only while the popover is open.
final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    enum Activity: Equatable {
        case idle
        case scanning(done: Int, total: Int)
        /// Cleaning, first step: the helper scans the chosen items again.
        case verifying(done: Int, total: Int)
        case deleting(index: Int, count: Int, path: String)

        var isCleaning: Bool {
            switch self {
            case .verifying, .deleting: return true
            case .idle, .scanning: return false
            }
        }

        var isScanning: Bool {
            if case .scanning = self { return true }
            return false
        }
    }

    /// The few numbers kept while the popover is closed.
    struct Summary {
        var finishedAt: Date
        /// Everything that can go without losing work.
        var safeBytes: Int64
        var count: Int
    }

    /// Below this the menu bar shows the icon alone: nothing worth a glance.
    static let quietBelowBytes: Int64 = 1_000_000_000

    private(set) var activity = Activity.idle
    private(set) var summary: Summary?
    private(set) var scanFailed = false
    /// Outcome of the last cleaning, until the owner dismisses it.
    private(set) var lastClean: CleanResult?
    private(set) var cleanError: String?

    /// Ids ticked in the list. Risky ones only get here through `acknowledged`.
    var selection = Set<String>()
    /// Risky ids the owner deliberately chose.
    var acknowledged = Set<String>()
    /// False while the selection is still the scan's suggestion.
    var selectionCustomized = false

    private var statusItem: NSStatusItem!
    private var popover: NSPopover?
    private(set) var popoverController: PopoverController?
    private var helper: HelperProcess?
    /// Tells callbacks of a helper that was replaced or cancelled to do nothing.
    private var run = 0
    private var timer: Timer?
    private var lastAttempt: Date?
    private var shownSymbol = ""
    /// Keeps the open popover in the app's appearance (see `showPopover`).
    private var appearanceObservation: NSKeyValueObservation?
    var selfTest: SelfTest?

    // MARK: - Life cycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.keyEquivalentsMenu(target: self)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "WorkClean"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel("WorkClean")
        }

        if let snapshot = loadSnapshot() { adopt(snapshot) }
        updateStatusItem()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)

        if let test = SelfTest(app: self) {
            selfTest = test
            test.start()
        } else {
            scheduleNextScan(minimumDelay: 3)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard activity.isCleaning, selfTest == nil else { return .terminateNow }
        closePopover()
        let alert = NSAlert()
        alert.messageText = L("Há uma limpeza em andamento", "A cleaning is in progress")
        alert.informativeText = L("Se você sair agora, a limpeza já iniciada continua até o fim, mas o resultado não será mostrado.",
                                  "If you quit now, the cleaning already started runs to the end, but its result will not be shown.")
        alert.addButton(withTitle: L("Continuar aberto", "Keep open"))
        alert.addButton(withTitle: L("Sair assim mesmo", "Quit anyway")).keyEquivalent = ""
        alert.buttons[0].keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        // A scan changes nothing: stop it. A cleaning helper is left to finish.
        if activity.isScanning { helper?.terminate() }
    }

    /// A menu bar app shows no main menu, but its key equivalents still work
    /// while the app is active: this is what makes ⌘Q, ⌘W and ⌘A do something.
    private static func keyEquivalentsMenu(target: AppController) -> NSMenu {
        let main = NSMenu()
        let item = NSMenuItem()
        let menu = NSMenu(title: "WorkClean")
        menu.addItem(withTitle: L("Fechar", "Close"), action: #selector(closePopover), keyEquivalent: "w").target = target
        menu.addItem(withTitle: L("Varrer agora", "Scan now"), action: #selector(scanNow), keyEquivalent: "r").target = target
        menu.addItem(withTitle: L("Sair do WorkClean", "Quit WorkClean"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        main.addItem(item)
        return main
    }

    // MARK: - Status item

    /// Menu bar images, made once: the W at rest, the system's symbols while busy.
    private static let idleImage = BrandMark.image(side: 18)
    private static let scanningImage = templateSymbol("arrow.triangle.2.circlepath")
    private static let cleaningImage = templateSymbol("trash")

    private static func templateSymbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let symbol: String
        let image: NSImage?
        var tip: String
        switch activity {
        case .idle:
            symbol = "workclean"
            image = Self.idleImage
            tip = "WorkClean"
        case .scanning:
            symbol = "arrow.triangle.2.circlepath"
            image = Self.scanningImage
            tip = L("WorkClean · varrendo o disco…", "WorkClean · scanning the disk…")
        case .verifying, .deleting:
            symbol = "trash"
            image = Self.cleaningImage
            tip = L("WorkClean · limpando…", "WorkClean · cleaning…")
        }
        if symbol != shownSymbol {
            shownSymbol = symbol
            button.image = image
        }
        var title = ""
        if let summary {
            if summary.safeBytes >= Self.quietBelowBytes { title = " " + Fmt.bytes(summary.safeBytes) }
            let time = DateFormatter.localizedString(from: summary.finishedAt, dateStyle: .short, timeStyle: .short)
            tip += summary.count == 0
                ? L("\nNada para limpar (varredura de \(time))", "\nNothing to clean (scan of \(time))")
                : L("\nAté \(Fmt.bytes(summary.safeBytes)) podem ser liberados sem risco (varredura de \(time))",
                    "\nUp to \(Fmt.bytes(summary.safeBytes)) can be freed safely (scan of \(time))")
        }
        if activity.isScanning, summary == nil { title = " …" }
        button.title = title
        button.toolTip = tip
    }

    /// Text beside the icon, for the self-test.
    var statusTitle: String { statusItem.button?.title ?? "" }
    var statusSymbol: String { shownSymbol }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            closePopover()
            statusItem.menu = makeMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            togglePopover()
        }
    }

    // MARK: - Popover

    func togglePopover() {
        if popover?.isShown == true { closePopover() } else { showPopover() }
    }

    func showPopover() {
        guard popover == nil, let button = statusItem.button else { return }
        let controller = PopoverController(app: self)
        let popover = NSPopover()
        // Stays open while a test drives it without the app being frontmost.
        popover.behavior = selfTest == nil ? .transient : .applicationDefined
        popover.animates = false
        popover.contentSize = PopoverController.size
        // A popover takes the appearance of the view it points at, and the
        // menu bar's follows the wallpaper. The guide's surfaces follow the
        // system (or the app) instead.
        popover.appearance = NSApp.effectiveAppearance
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak popover] app, _ in
            popover?.appearance = app.effectiveAppearance
        }
        popover.contentViewController = controller
        popover.delegate = self
        self.popover = popover
        popoverController = controller
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        controller.view.window?.makeKey()
    }

    @objc func closePopover() {
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        // Nothing of the list stays in memory while it is not on screen.
        appearanceObservation = nil
        popover?.contentViewController = nil
        popover = nil
        popoverController = nil
    }

    // MARK: - Menu

    /// Built when asked for and thrown away after use.
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        if activity.isScanning {
            _ = add(L("Cancelar a varredura", "Cancel the scan"), #selector(cancelScan))
        } else {
            add(L("Varrer agora", "Scan now"), #selector(scanNow), key: "r").isEnabled = activity == .idle
        }
        menu.addItem(.separator())
        let login = add(L("Abrir ao iniciar a sessão", "Open at login"), #selector(toggleLoginItem))
        login.isEnabled = LoginItem.isAvailable
        login.state = LoginItem.isEnabled ? .on : .off
        let cli = add(L("Instalar o comando “workclean” no Terminal…", "Install the “workclean” command in Terminal…"), #selector(installCLI))
        cli.isEnabled = CLIInstaller.bundledTool != nil
        _ = add(L("Abrir o arquivo de configuração", "Open the configuration file"), #selector(openConfig))
        menu.addItem(.separator())
        menu.addItem(withTitle: "WorkClean \(WorkClean.version)", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(withTitle: L("Sair do WorkClean", "Quit WorkClean"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @objc func scanNow() { startScan(automatic: false) }

    @objc func cancelScan() {
        guard activity.isScanning else { return }
        run += 1
        helper?.terminate()
        helper = nil
        setActivity(.idle)
        scheduleNextScan(minimumDelay: 60)
        popoverController?.reload()
    }

    @objc private func toggleLoginItem() {
        closePopover()
        if let problem = LoginItem.toggle() {
            showMessage(problem.title, problem.text)
        }
    }

    @objc private func installCLI() {
        closePopover()
        let outcome = CLIInstaller.install()
        showMessage(outcome.title, outcome.text)
    }

    /// Opens the settings file in the default editor, creating it with the defaults first.
    @objc private func openConfig() {
        closePopover()
        let url = Env.configURL
        if !FileManager.default.fileExists(atPath: url.path) { try? Env.loadConfig().save(to: url) }
        if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func showMessage(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Findings

    func loadSnapshot() -> ScanSnapshot? { ScanSnapshot.load(from: Env.snapshotURL) }

    /// Takes the figures of a snapshot and fits the selection to it.
    private func adopt(_ snapshot: ScanSnapshot) {
        summary = Summary(finishedAt: snapshot.finishedAt, safeBytes: snapshot.reclaimable(snapshot.safeIDs),
                          count: snapshot.items.count)
        if selectionCustomized {
            // Keep the owner's choices that still stand. Something that became
            // risky since it was ticked needs to be chosen again.
            var kept = Set<String>()
            for item in snapshot.items where selection.contains(item.id) {
                switch item.risk {
                case .safe: kept.insert(item.id)
                case .caution: if acknowledged.contains(item.id) { kept.insert(item.id) }
                case .blocked: break
                }
            }
            selection = kept
            acknowledged.formIntersection(kept)
        } else {
            selection = Set(snapshot.suggestedIDs)
            acknowledged = []
        }
    }

    private func setActivity(_ new: Activity) {
        let old = activity
        activity = new
        // Progress lines arrive several times a second: the menu bar is only
        // touched when what it shows changes.
        if old.isScanning != new.isScanning || old.isCleaning != new.isCleaning || new == .idle {
            updateStatusItem()
        }
        popoverController?.activityChanged()
    }

    // MARK: - Scanning

    /// Starts a scan unless something is already running (requests coalesce).
    /// - Parameter automatic: scheduled rather than asked for: fewer threads, lower priority.
    func startScan(automatic: Bool) {
        guard activity == .idle else { return }
        lastAttempt = Date()
        run += 1
        let run = self.run
        var succeeded = false
        var arguments = ["scan", "--out", Env.snapshotURL.path]
        if automatic { arguments += ["--threads", "3"] }
        helper = HelperProcess(arguments: arguments, gentle: automatic, onLine: { [weak self] line in
            guard let self, self.run == run else { return }
            let parts = line.split(separator: " ")
            if parts.count == 3, parts[0] == "P", let done = Int(parts[1]), let total = Int(parts[2]) {
                self.setActivity(.scanning(done: done, total: total))
            } else if line == "OK" {
                succeeded = true
            }
        }, onExit: { [weak self] status in
            guard let self, self.run == run else { return }
            self.scanEnded(succeeded: succeeded && status == 0)
        })
        guard helper != nil else {
            scanFailed = true
            scheduleNextScan(minimumDelay: 60)
            popoverController?.reload()
            return
        }
        scanFailed = false
        setActivity(.scanning(done: 0, total: 0))
        popoverController?.reload()
    }

    private func scanEnded(succeeded: Bool) {
        helper = nil
        scanFailed = !succeeded
        if succeeded, let snapshot = loadSnapshot() { adopt(snapshot) }
        setActivity(.idle)
        scheduleNextScan(minimumDelay: 60)
        popoverController?.reload()
    }

    /// One timer for the next automatic scan; nothing runs in between. After
    /// a sleep the system fires an overdue timer on wake, and `didWake` sets
    /// it again anyway.
    private func scheduleNextScan(minimumDelay: TimeInterval) {
        timer?.invalidate()
        timer = nil
        let hours = Env.loadConfig().scanIntervalHours
        guard hours > 0 else { return }
        // Count from the last attempt too, so a scan that keeps failing is not retried in a loop.
        let last = max(summary?.finishedAt ?? .distantPast, lastAttempt ?? .distantPast)
        let delay = max(last.addingTimeInterval(hours * 3_600).timeIntervalSinceNow, minimumDelay)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.timer = nil
            self?.startScan(automatic: true)
        }
        timer.tolerance = min(delay / 10, 600)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func didWake(_ notification: Notification) {
        // Give the machine a minute to settle before reading the disk.
        if activity == .idle { scheduleNextScan(minimumDelay: 60) }
    }

    // MARK: - Cleaning

    /// Hands the request to a cleaning helper. Confirmation has already
    /// happened in the popover; nothing else calls this.
    func startClean(_ request: CleanRequest) {
        guard !activity.isCleaning, !request.targets.isEmpty,
              let input = try? JSONEncoder().encode(request) else { return }
        // A self-test only ever cleans a fixture, however it got here.
        if selfTest != nil, !SelfTest.pointsAtFixture { return }
        if activity.isScanning {
            // The scan would be out of date the moment the cleaning ends.
            helper?.terminate()
            helper = nil
        }
        run += 1
        let run = self.run
        lastClean = nil
        cleanError = nil
        var result: CleanResult?
        helper = HelperProcess(arguments: ["clean"], input: input, gentle: false, onLine: { [weak self] line in
            guard let self, self.run == run else { return }
            if line.hasPrefix("R ") {
                result = try? JSONDecoder().decode(CleanResult.self, from: Data(line.dropFirst(2).utf8))
                return
            }
            let parts = line.split(separator: " ", maxSplits: 3)
            if parts.count == 3, parts[0] == "P", let done = Int(parts[1]), let total = Int(parts[2]) {
                self.setActivity(.verifying(done: done, total: total))
            } else if parts.count == 4, parts[0] == "C", let index = Int(parts[1]), let count = Int(parts[2]) {
                self.setActivity(.deleting(index: index, count: count, path: String(parts[3])))
            }
        }, onExit: { [weak self] status in
            guard let self, self.run == run else { return }
            self.cleanEnded(result, status: status)
        })
        guard helper != nil else {
            cleanError = L("Não foi possível iniciar a limpeza. Nada foi apagado.", "Could not start the cleaning. Nothing was deleted.")
            popoverController?.reload()
            return
        }
        setActivity(.verifying(done: 0, total: 0))
        popoverController?.reload()
    }

    private func cleanEnded(_ result: CleanResult?, status: Int32) {
        helper = nil
        if let result {
            lastClean = result
            // Take what is gone off the stored findings right away; the scan
            // started below brings the exact figures.
            if var snapshot = loadSnapshot() {
                snapshot.remove(ids: result.cleanedIDs)
                try? snapshot.save(to: Env.snapshotURL)
                selection.subtract(result.cleanedIDs)
                acknowledged.formIntersection(selection)
                selectionCustomized = !selection.isEmpty
                adopt(snapshot)
            }
        } else {
            cleanError = L("A limpeza parou antes de terminar (código \(status)). "
                            + "Parte dos itens pode ter sido apagada; a nova varredura mostra o que restou.",
                           "The cleaning stopped before finishing (code \(status)). "
                            + "Some items may have been deleted; the new scan shows what is left.")
        }
        setActivity(.idle)
        popoverController?.reload()
        // Refresh: the full picture again, at the pace of an automatic scan.
        startScan(automatic: true)
    }

    /// Self-test only: puts the app in a state without running a helper, so
    /// progress and result screens can be checked. Does nothing otherwise.
    func showStateForSelfTest(_ new: Activity, result: CleanResult? = nil, error: String? = nil) {
        guard selfTest != nil else { return }
        lastClean = result
        cleanError = error
        setActivity(new)
        popoverController?.reload()
    }

    func dismissCleanResult() {
        lastClean = nil
        cleanError = nil
        popoverController?.reload()
    }
}
