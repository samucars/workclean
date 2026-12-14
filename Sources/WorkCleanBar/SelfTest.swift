import AppKit
import WorkCleanCore

/// Drives the real controls without a person, for checking a build:
///
///     WORKCLEAN_SELFTEST=<output folder> \
///     WORKCLEAN_SELFTEST_STEPS="scan;wait;open;shot:list;toggle:/wt-dirty;press:confirm;dump:end;quit" \
///     WorkClean.app/Contents/MacOS/WorkCleanBar
///
/// Steps: `scan`, `wait` (until idle), `open`, `close`, `sleep:<s>`,
/// `toggle:<group name | end of an item id | kind|end of id>`,
/// `press:<button id>`, `key:<esc|cmd-w|cmd-q>`, `menu:<start of title>`,
/// `shot:<name>` (PNG of the popover), `dump:<name>` (JSON of what is shown),
/// `mem:<label>`, `install-cli`, `quit`.
///
/// Rows get real mouse events and buttons `performClick`, so everything goes
/// through the normal code. Confirming anything is refused unless the
/// settings point at a fixture in the temporary folder with caches off: a
/// test can never delete real data.
final class SelfTest {
    private unowned let app: AppController
    private let output: URL
    private var steps: [String]
    private var timer: Timer?

    init?(app: AppController) {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["WORKCLEAN_SELFTEST"], !folder.isEmpty else { return nil }
        self.app = app
        output = URL(fileURLWithPath: folder)
        steps = (environment["WORKCLEAN_SELFTEST_STEPS"] ?? "").split(separator: ";").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    /// The settings name only folders inside the temporary directory and no caches.
    static var pointsAtFixture: Bool {
        guard Env.configOverride != nil else { return false }
        let config = Env.loadConfig()
        guard !config.caches, !config.roots.isEmpty else { return false }
        func real(_ path: String) -> String {
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
        }
        let temporary = real(NSTemporaryDirectory())
        return config.roots.allSatisfy { real($0).hasPrefix(temporary + "/") }
    }

    func start() {
        log("self-test: \(steps.count) steps, fixture=\(Self.pointsAtFixture)")
        next(after: 0.5)
    }

    private func log(_ text: String) {
        print(text)
        fflush(stdout)
    }

    private func next(after delay: TimeInterval = 0.25) {
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.runStep() }
    }

    private func fail(_ message: String) -> Never {
        log("FAIL " + message)
        exit(1)
    }

    private func runStep() {
        guard !steps.isEmpty else { return }
        let step = steps.removeFirst()
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        log("step " + step)
        switch parts[0] {
        case "scan":
            app.scanNow()
        case "wait":
            // Wait for whatever is running, including the scan that follows a cleaning.
            if app.activity != .idle {
                steps.insert(step, at: 0)
                return next(after: 0.3)
            }
        case "open":
            app.showPopover()
        case "close":
            app.closePopover()
        case "sleep":
            return next(after: Double(argument) ?? 1)
        case "toggle":
            guard let row = app.popoverController?.row(matching: argument) else { fail("no row for \(argument)") }
            click(row, at: NSPoint(x: row.boxArea.maxX - 12, y: row.bounds.midY))
        case "press":
            if argument == "confirm", !Self.pointsAtFixture {
                fail("confirming is only allowed against a fixture in the temporary folder")
            }
            guard let button = app.popoverController?.control(argument) else { fail("no button \(argument)") }
            button.performClick(nil)
        case "key":
            key(argument)
        case "menu":
            // The item of the "…" menu whose title starts like this, chosen as a click would choose it.
            guard let item = app.makeMenu().items.first(where: { $0.title.hasPrefix(argument) }), item.isEnabled,
                  let action = item.action else { fail("no enabled menu item \(argument)") }
            NSApp.sendAction(action, to: item.target, from: item)
        case "mem":
            log(String(format: "mem %@ footprint %.1f MB", argument, Double(Self.footprint()) / 1_000_000))
        case "shot":
            shot(argument)
        case "dump":
            dump(argument)
        case "install-cli":
            guard ProcessInfo.processInfo.environment["WORKCLEAN_CLI_DIR"] != nil else { fail("WORKCLEAN_CLI_DIR not set") }
            let outcome = CLIInstaller.install()
            write(["title": outcome.title, "text": outcome.text, "ok": outcome.ok], to: "cli.json")
        case "quit":
            NSApp.terminate(nil)
            return
        default:
            fail("unknown step \(step)")
        }
        next()
    }

    /// A mouse click delivered through the window, as the window server would deliver it.
    private func click(_ view: NSView, at point: NSPoint) {
        guard let window = view.window else { fail("view is not on screen") }
        view.displayIfNeeded()
        log("click in \(type(of: view)): window key=\(window.isKeyWindow), app active=\(NSApp.isActive)")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { fail("no event") }
            window.sendEvent(event)
        }
    }

    /// A key press sent through the application, as the window server would send it: `esc`, `cmd-w`, `cmd-q`.
    private func key(_ name: String) {
        let keys: [String: (String, UInt16, NSEvent.ModifierFlags)] = [
            "esc": ("\u{1b}", 53, []), "cmd-w": ("w", 13, .command), "cmd-q": ("q", 12, .command),
        ]
        guard let (characters, code, flags) = keys[name] else { fail("unknown key \(name)") }
        let window = NSApp.keyWindow
        log("key \(name): app active=\(NSApp.isActive) key window=\(window != nil)")
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { fail("no event") }
        NSApp.sendEvent(event)
    }

    /// The process's memory as Activity Monitor counts it.
    static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    private func write(_ object: Any, to name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: output.appendingPathComponent(name))
    }

    /// The popover drawn into a PNG by AppKit itself: needs no screen recording permission.
    private func shot(_ name: String) {
        guard let view = app.popoverController?.view else { fail("popover is closed") }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail("no bitmap") }
        // The popover's translucent backing is not part of the view: paint a stand-in.
        if let context = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
    }

    private func dump(_ name: String) {
        var state: [String: Any] = [
            "activity": "\(app.activity)",
            "popoverOpen": app.popoverController != nil,
            "statusTitle": app.statusTitle,
            "statusSymbol": app.statusSymbol,
            "scanFailed": app.scanFailed,
            "selection": app.selection.sorted(),
            "acknowledged": app.acknowledged.sorted(),
            "menu": app.makeMenu().items.map { item in
                item.isSeparatorItem ? "—" : "\(item.state == .on ? "✓ " : "")\(item.title)\(item.isEnabled ? "" : " (desativado)")"
            },
        ]
        if let summary = app.summary {
            state["summary"] = ["count": summary.count, "safe": Fmt.bytes(summary.safeBytes)]
        }
        if let result = app.lastClean, let data = try? JSONEncoder().encode(result),
           let object = try? JSONSerialization.jsonObject(with: data) {
            state["lastClean"] = object
        }
        if let popover = app.popoverController { state["popover"] = popover.describe() }
        write(state, to: name + ".json")
    }
}
