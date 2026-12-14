import AppKit
import WorkCleanCore

// Everything in the popover is drawn by hand in a few flipped views, without
// text fields, stack views, Auto Layout or layers of their own (the one layer
// is a plain colour behind the popover, `SurfaceBackdrop`): each band (header,
// summary, shortcuts, footer, a screen that replaces the list) is one view,
// each list row is one view, and the only other views are the buttons, kept
// as real `NSButton`s so keyboard, VoiceOver and the self-test can press them.
//
// See main.swift for why the window is drawn on the CPU (CA_ACCEL_BACKING=0):
// with the GPU path every confirmation briefly cost ~50 MB.

// MARK: - Symbols

/// An SF Symbol painted in one colour, which may be dynamic: the symbol is
/// rasterised once per screen scale and used as a mask, and the colour is
/// resolved each time it is drawn.
final class Glyph {
    private let image: NSImage
    private var mask: (scale: CGFloat, image: CGImage)?
    let size: NSSize

    init(_ name: String, size points: CGFloat, weight: NSFont.Weight = .regular) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: points, weight: weight))
            ?? NSImage(size: NSSize(width: points, height: points))
        size = image.size
    }

    /// Draws centred on `center` in a flipped view.
    func draw(center: NSPoint, color: NSColor) {
        let rect = NSRect(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        draw(in: rect, color: color)
    }

    func draw(in rect: NSRect, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = max(context.userSpaceToDeviceSpaceTransform.a.magnitude, 1)
        if mask?.scale != scale {
            var proposed = NSRect(origin: .zero, size: size)
            guard let cgImage = image.cgImage(forProposedRect: &proposed, context: nil,
                                              hints: [.ctm: AffineTransform(scale: scale)]) else { return }
            mask = (scale, cgImage)
        }
        guard let mask else { return }
        context.saveGState()
        // The views are flipped; a mask image is not.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let local = CGRect(origin: .zero, size: rect.size)
        context.clip(to: local, mask: mask.image)
        color.setFill()
        context.fill(local)
        context.restoreGState()
    }
}

enum Glyphs {
    static let folder = Glyph("folder", size: 15)
    static let dependencies = Glyph("shippingbox", size: 15)
    static let worktree = Glyph("arrow.triangle.branch", size: 15)
    static let cache = Glyph("square.stack.3d.up", size: 15)
    static let records = Glyph("list.bullet.rectangle", size: 15)
    static let locked = Glyph("lock.fill", size: 15)
    static let reveal = Glyph("magnifyingglass", size: 12)
    static let drive = Glyph("internaldrive", size: 15)
    static let refresh = Glyph("arrow.clockwise", size: 15, weight: .medium)
    static let more = Glyph("ellipsis", size: 13, weight: .medium)
    static let check = Glyph("checkmark", size: 12, weight: .semibold)
    static let paneTrash = Glyph("trash", size: 33)
    static let paneSuccess = Glyph("checkmark.circle.fill", size: 33)
    static let paneDone = Glyph("checkmark.circle", size: 33)
    static let paneScan = Glyph("arrow.triangle.2.circlepath", size: 31)
    static let paneSearch = Glyph("magnifyingglass", size: 31)

    /// The orange triangle keeps its dark "!" (two colours: drawn as a palette symbol).
    static func warning(size points: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: points, weight: .regular)
                .applying(.init(paletteColors: [Theme.warningInk, .systemOrange])))
    }

    static let rowWarning = warning(size: 15)
    static let paneWarning = warning(size: 33)
}

enum Draw {
    static func image(_ image: NSImage?, center: NSPoint) {
        guard let image else { return }
        let size = image.size
        image.draw(in: NSRect(x: (center.x - size.width / 2).rounded(), y: (center.y - size.height / 2).rounded(),
                              width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func fill(_ rect: NSRect, radius: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// A 1 pt line inside `rect`'s edge.
    static func stroke(_ rect: NSRect, radius: CGFloat, _ color: NSColor) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        path.lineWidth = 1
        path.stroke()
    }

    static func hairline(x: CGFloat, from top: CGFloat, to bottom: CGFloat, _ color: NSColor) {
        color.setFill()
        NSRect(x: x, y: top, width: 1, height: bottom - top).fill()
    }

    static func hairline(y: CGFloat, from left: CGFloat, to right: CGFloat, _ color: NSColor) {
        color.setFill()
        NSRect(x: left, y: y, width: right - left, height: 1).fill()
    }

    /// The guide's tick box: 14 pt, filled with the accent when on or mixed.
    static func checkbox(at origin: NSPoint, state: NSControl.StateValue, enabled: Bool) {
        let box = NSRect(origin: origin, size: NSSize(width: 14, height: 14))
        if state == .off {
            stroke(box, radius: 3.5, enabled ? Theme.controlBorder : Theme.controlBorderDisabled)
            return
        }
        fill(box, radius: 3.5, enabled ? Theme.accentFill : Theme.accentDisabled)
        Theme.onAccent.set()
        if state == .mixed {
            NSBezierPath(roundedRect: NSRect(x: box.minX + 3.5, y: box.midY - 0.75, width: 7, height: 1.5),
                         xRadius: 0.75, yRadius: 0.75).fill()
        } else {
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + 3.4, y: box.minY + 7.3))
            tick.line(to: NSPoint(x: box.minX + 5.9, y: box.minY + 9.8))
            tick.line(to: NSPoint(x: box.minX + 10.6, y: box.minY + 4.4))
            tick.lineWidth = 1.7
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            tick.stroke()
        }
    }

    /// A capsule split into parts, each `(fraction, colour)`, to scale.
    static func bar(_ rect: NSRect, parts: [(CGFloat, NSColor)], rest: NSColor) {
        NSGraphicsContext.saveGraphicsState()
        let radius = rect.height / 2
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        rest.setFill()
        rect.fill()
        var x = rect.minX
        for (fraction, color) in parts where fraction > 0 {
            // Anything there gets at least a sliver, so it never disappears.
            let width = max(rect.width * min(fraction, 1), radius * 2)
            color.setFill()
            NSRect(x: x, y: rect.minY, width: min(width, rect.maxX - x), height: rect.height).fill()
            x += width
            if x >= rect.maxX { break }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// "agora há pouco · já mesclada" → "Agora há pouco · Já mesclada": the
/// guide's sentence case, per part, leaving names such as node_modules alone.
func sentenceCase(_ text: String) -> String {
    text.components(separatedBy: " · ").map { part in
        guard let first = part.first, first.isLowercase else { return part }
        let word = part.prefix { $0 != " " }
        guard word.allSatisfy(\.isLetter) else { return part }
        return first.uppercased() + part.dropFirst()
    }.joined(separator: " · ")
}

// MARK: - Buttons

/// A button drawn by hand in the guide's styles. It stays an `NSButton`:
/// identifiers, `performClick`, key equivalents and VoiceOver all work.
final class FlatButton: NSButton {
    enum Style {
        /// "Limpar…": accent fill, white bold text.
        case accent
        /// Pane buttons: group fill, divider border.
        case secondary
        /// "Apagar em definitivo".
        case destructive
        /// Pane buttons that move on: accent fill, white semibold text.
        case primary
        /// 30 pt round header button with a symbol.
        case circle(Glyph)
    }

    let style: Style

    init(_ title: String, id: String, style: Style, target: AnyObject?, action: Selector?) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        identifier = NSUserInterfaceItemIdentifier(id)
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
        if case .circle = style { setAccessibilityLabel(title) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Controls blend with what is behind them in a popover; the guide's colours are opaque.
    override var allowsVibrancy: Bool { false }

    /// Width that fits the title with the guide's padding.
    func fittingWidth(minimum: CGFloat) -> CGFloat {
        max(minimum, Theme.paneButtonStyle.width(title) + 56)
    }

    private var shape: NSBezierPath {
        switch style {
        case .circle: return NSBezierPath(ovalIn: bounds)
        default: return NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let pressed = isHighlighted
        switch style {
        case let .circle(glyph):
            Theme.group.setFill()
            shape.fill()
            Draw.stroke(bounds, radius: bounds.height / 2, Theme.divider)
            glyph.draw(center: NSPoint(x: bounds.midX, y: bounds.midY),
                       color: isEnabled ? Theme.primary : Theme.controlBorderDisabled)
        case .secondary:
            Draw.fill(bounds, radius: 8, Theme.group)
            Draw.stroke(bounds, radius: 8, Theme.divider)
            drawTitle(Theme.paneButtonStyle)
        case .accent, .primary:
            Draw.fill(bounds, radius: 8, isEnabled ? Theme.accentFill : Theme.accentDisabled)
            if case .accent = style {
                drawTitle(isEnabled ? Theme.mainButtonStyle : Theme.mainButtonDisabledStyle)
            } else {
                drawTitle(Theme.paneButtonOnFillStyle)
            }
        case .destructive:
            Draw.fill(bounds, radius: 8, Theme.destructive)
            drawTitle(Theme.paneButtonOnFillStyle)
        }
        if pressed {
            Theme.pressedOverlay.setFill()
            shape.fill()
        }
    }

    private func drawTitle(_ style: TextStyle) {
        let baseline = (bounds.midY + style.font.capHeight / 2).rounded()
        style.draw(title, x: 4, baseline: baseline, width: bounds.width - 8)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }
}

/// One choice of the shortcut bar ("Sugeridos", "Tudo sem risco", "Nada").
/// The bar draws the outline and separators; the segment its own fill.
final class SegmentButton: NSButton {
    var isChosen = false {
        didSet { if isChosen != oldValue { needsDisplay = true } }
    }

    init(_ title: String, id: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        identifier = NSUserInterfaceItemIdentifier(id)
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryPushIn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var allowsVibrancy: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let fill = bounds.insetBy(dx: 0, dy: 3)
        if isChosen { Draw.fill(fill, radius: 7, Theme.activeSurface) }
        if isHighlighted { Draw.fill(fill, radius: 7, Theme.pressedOverlay) }
        let style = isChosen ? Theme.segmentSelectedStyle : Theme.segmentStyle
        let baseline = (bounds.midY + style.font.capHeight / 2).rounded()
        let textWidth = style.width(title)
        if isChosen {
            let glyph = Glyphs.check
            let start = ((bounds.width - (glyph.size.width + 10 + textWidth)) / 2).rounded()
            glyph.draw(center: NSPoint(x: start + glyph.size.width / 2, y: bounds.midY), color: Theme.activeText)
            style.draw(title, x: start + glyph.size.width + 10, baseline: baseline, width: textWidth + 1)
        } else {
            style.draw(title, x: ((bounds.width - textWidth) / 2).rounded(), baseline: baseline, width: textWidth + 1)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 3), xRadius: 7, yRadius: 7).fill()
    }

    override func accessibilityValue() -> Any? { isChosen ? 1 : 0 }
}

/// The guide's segmented control: three segments sized to their labels,
/// a check on the one that matches the selection, none when it was customised.
final class ShortcutBar: NSView {
    let segments: [SegmentButton]

    init(frame: NSRect, segments: [SegmentButton]) {
        self.segments = segments
        super.init(frame: frame)
        segments.forEach(addSubview)
        layoutSegments()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private var outline: NSRect { NSRect(x: 20, y: 7.5, width: bounds.width - 40, height: 33) }

    /// Widths follow the labels (room for the check included), the rest shared equally.
    private func layoutSegments() {
        let inner = outline.insetBy(dx: 3, dy: 0)
        let natural = segments.map { Theme.segmentSelectedStyle.width($0.title) + 20 }
        let spare = max((inner.width - natural.reduce(0, +)) / CGFloat(segments.count), 0)
        var x = inner.minX
        for (segment, width) in zip(segments, natural) {
            let full = (width + spare).rounded()
            segment.frame = NSRect(x: x, y: outline.minY, width: full, height: outline.height)
            x += full
        }
        if let last = segments.last { last.frame.size.width = inner.maxX - last.frame.minX }
    }

    func choose(_ index: Int?) {
        for (offset, segment) in segments.enumerated() { segment.isChosen = offset == index }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Draw.stroke(outline, radius: 10, Theme.divider)
        // A separator only between two segments that are not chosen.
        for (left, right) in zip(segments, segments.dropFirst()) where !left.isChosen && !right.isChosen {
            Draw.hairline(x: (right.frame.minX - 0.5).rounded(), from: outline.minY + 8, to: outline.maxY - 8, Theme.divider)
        }
    }
}

// MARK: - Bands

/// 0–48: the W, the name, when the findings are from, and two round buttons.
final class HeaderView: NSView {
    private static let mark = BrandMark.image(side: 20, color: Theme.brand)

    var status = "" { didSet { if status != oldValue { needsDisplay = true } } }
    var statusIsProblem = false { didSet { if statusIsProblem != oldValue { needsDisplay = true } } }
    /// 0...1 while a scan runs over older findings: a thin line along the bottom.
    var progress: Double? { didSet { if progress != oldValue { needsDisplay = true } } }
    /// Panes put a line under the header; the list does not.
    var showsDivider = false { didSet { if showsDivider != oldValue { needsDisplay = true } } }

    let refreshButton: FlatButton
    let menuButton: FlatButton

    init(frame: NSRect, target: AnyObject, refresh: Selector, menu: Selector) {
        refreshButton = FlatButton(L("Varrer agora", "Scan now"), id: "scan-header", style: .circle(Glyphs.refresh), target: target, action: refresh)
        menuButton = FlatButton(L("Mais opções", "More options"), id: "menu", style: .circle(Glyphs.more), target: target, action: menu)
        super.init(frame: frame)
        refreshButton.frame = NSRect(x: frame.width - 88, y: 9, width: 30, height: 30)
        menuButton.frame = NSRect(x: frame.width - 50, y: 9, width: 30, height: 30)
        refreshButton.toolTip = L("Varrer agora (⌘R). Nada é apagado ao varrer.", "Scan now (⌘R). Scanning deletes nothing.")
        menuButton.toolTip = L("Varrer agora, abrir ao iniciar a sessão, instalar o comando, sair",
                                "Scan now, open at login, install the command, quit")
        addSubview(refreshButton)
        addSubview(menuButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Self.mark.draw(in: NSRect(x: 20, y: 14, width: 20, height: 20), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        Theme.appNameStyle.draw("WorkClean", x: 49, baseline: 30)
        let style = statusIsProblem ? Theme.headerFailedStyle : Theme.headerTimeStyle
        let right = refreshButton.frame.minX - 14
        let width = min(style.width(status), right - 160)
        style.draw(status, x: right - width, baseline: 29, width: width)
        if showsDivider { Draw.hairline(y: bounds.height - 1, from: 0, to: bounds.width, Theme.divider) }
        if let progress {
            Theme.storageFree.setFill()
            NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2).fill()
            Theme.accentFill.setFill()
            NSRect(x: 0, y: bounds.height - 2, width: (bounds.width * min(max(progress, 0.02), 1)).rounded(), height: 2).fill()
        }
    }
}

/// 48–112: the safe total, and the disk with a bar to scale.
final class SummaryView: NSView {
    struct Content: Equatable {
        var safe: Int64 = 0
        var free: Int64 = 0
        var total: Int64 = 0
    }

    var content = Content() {
        didSet {
            guard content != oldValue else { return }
            safeText = Fmt.bytes(content.safe)
            volumeText = content.total > 0
                ? L("\(Fmt.bytes(content.free)) livres de \(Fmt.bytes(content.total))", "\(Fmt.bytes(content.free)) free of \(Fmt.bytes(content.total))")
                : ""
            toolTip = content.total > 0
                ? L("Em roxo, o que pode ser liberado sem risco; em cinza, o resto do espaço ocupado; o claro está livre.",
                    "In purple, what can be freed safely; in grey, the rest of the used space; the light part is free.")
                : nil
            needsDisplay = true
        }
    }

    private(set) var safeText = ""
    private(set) var volumeText = ""

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.bigTotalStyle.draw(safeText, x: 20, baseline: 30, width: 220)
        Theme.captionStyle.draw(L("Podem ser liberados sem risco", "Can be freed safely"), x: 21, baseline: 49, width: 220)
        Draw.hairline(x: 253, from: 9, to: 51, Theme.divider)
        guard content.total > 0 else { return }
        Glyphs.drive.draw(center: NSPoint(x: 281, y: 17.5), color: Theme.secondary)
        Theme.volumeStyle.drawRight(volumeText, right: bounds.width - 20, baseline: 22)
        let total = CGFloat(content.total)
        let safe = CGFloat(min(content.safe, content.total - content.free))
        let used = CGFloat(max(content.total - content.free, 0)) - safe
        Draw.bar(NSRect(x: 273, y: 34, width: bounds.width - 20 - 273, height: 8),
                 parts: [(safe / total, Theme.accentFill), (used / total, Theme.storageUsed)], rest: Theme.storageFree)
    }
}

/// 500–560: what is selected, and "Limpar…" (hidden while a pane asks something).
final class FooterView: NSView {
    var total = "" { didSet { if total != oldValue { needsDisplay = true } } }
    var count = "" { didSet { if count != oldValue { needsDisplay = true } } }
    /// Panes show one quiet line and no button.
    var compact = false {
        didSet {
            cleanButton.isHidden = compact
            if compact != oldValue { needsDisplay = true }
        }
    }

    let cleanButton: FlatButton

    init(frame: NSRect, target: AnyObject, clean: Selector) {
        cleanButton = FlatButton(L("Limpar…", "Clean…"), id: "clean", style: .accent, target: target, action: clean)
        super.init(frame: frame)
        cleanButton.frame = NSRect(x: frame.width - 144, y: 14, width: 124, height: 32)
        cleanButton.toolTip = L("Mostra o que será apagado e pede confirmação", "Shows what will be deleted and asks for confirmation")
        addSubview(cleanButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// The line as a sentence, for VoiceOver and the self-test.
    var line: String { total.isEmpty ? count : total + " · " + count }

    override func draw(_ dirtyRect: NSRect) {
        Draw.hairline(y: 0, from: 0, to: bounds.width, Theme.divider)
        let room = (compact ? bounds.width : cleanButton.frame.minX) - 40
        if compact || total.isEmpty {
            Theme.footerCountStyle.draw(line, x: 20, baseline: 35, width: room)
        } else {
            Theme.footerTotalStyle.draw(total, x: 20, baseline: 35, width: room)
            let x = 20 + Theme.footerTotalStyle.width(total) + 12
            Theme.footerCountStyle.draw("· " + count, x: x, baseline: 35, width: room + 20 - x)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { line }
}

// MARK: - Panes

/// A screen that takes the place of the summary, shortcuts and list: a
/// symbol, a title, a few short lines and up to two buttons, all drawn here
/// (no text fields or stack views; laid out once per content, not per draw).
final class PaneView: NSView {
    enum Symbol {
        case glyph(Glyph, NSColor)
        case image(NSImage?)
    }

    struct Line {
        var text: String
        var risky = false
        /// A path: one line, cut in the middle when too long.
        var path = false
    }

    private var symbol = Symbol.image(nil)
    private(set) var title = ""
    private(set) var lines: [Line] = []
    /// 0...1 shows a bar under the lines.
    var progress: Double? { didSet { if progress != oldValue { needsDisplay = true } } }
    private(set) var buttons: [FlatButton] = []

    // Laid out once per content, not per draw.
    private var symbolTop: CGFloat = 0
    private var titleRect = NSRect.zero
    private var lineRects: [NSRect] = []
    private var progressRect = NSRect.zero

    override var isFlipped: Bool { true }

    private static let width: CGFloat = 440
    private static let titleLine: CGFloat = 22
    private static let bodyLine: CGFloat = 20
    private static let pitch: CGFloat = 26

    func show(symbol: Symbol, title: String, lines: [Line], progress: Double? = nil, buttons: [FlatButton]) {
        self.symbol = symbol
        self.title = title
        self.lines = lines
        self.progress = progress
        self.buttons.forEach { $0.removeFromSuperview() }
        self.buttons = buttons
        buttons.forEach(addSubview)
        layoutContent()
        needsDisplay = true
    }

    /// Changes the lines only (cleaning progress); the layout is redone.
    func update(lines: [Line], progress: Double?) {
        self.lines = lines
        self.progress = progress
        layoutContent()
        needsDisplay = true
    }

    private static func style(_ line: Line) -> TextStyle {
        line.path ? Theme.panePathStyle : (line.risky ? Theme.paneRiskStyle : Theme.paneBodyStyle)
    }

    /// Height of a wrapped paragraph, in whole lines.
    private func height(_ text: String, _ style: TextStyle, line: CGFloat) -> CGFloat {
        let rect = (text as NSString).boundingRect(with: NSSize(width: Self.width, height: 1_000),
                                                   options: [.usesLineFragmentOrigin], attributes: style.attributes)
        return max((rect.height / line).rounded(.up), 1) * line
    }

    /// The guide's spacing: symbol, title 70 pt lower (baseline), first line
    /// 38 pt under the title, lines 26 pt apart, buttons 44 pt under the last.
    private func layoutContent() {
        let left = ((bounds.width - Self.width) / 2).rounded()
        let titleHeight = height(title, Theme.paneTitleStyle, line: Self.titleLine)
        let bodyHeights = lines.map { $0.path ? Self.bodyLine : height($0.text, Self.style($0), line: Self.bodyLine) }
        // Baselines relative to the symbol's top.
        let titleBaseline = 70.5 + titleHeight - Self.titleLine
        var baseline = titleBaseline + 37.5
        var relative: [(CGFloat, CGFloat)] = []
        for height in bodyHeights {
            relative.append((baseline, height))
            baseline += Self.pitch + height - Self.bodyLine
        }
        let lastBaseline = baseline - Self.pitch
        var bottom = lines.isEmpty ? titleBaseline + 8 : lastBaseline + 8
        var progressTop: CGFloat?
        if progress != nil {
            progressTop = bottom + 18
            bottom = progressTop! + 6
        }
        var buttonsTop: CGFloat?
        if !buttons.isEmpty {
            buttonsTop = (lines.isEmpty ? titleBaseline : lastBaseline) + 44
            if let progressTop { buttonsTop = max(buttonsTop!, progressTop + 30) }
            bottom = buttonsTop! + 32
        }
        let top = max(((bounds.height - bottom) / 2).rounded() - 7, 16)
        symbolTop = top
        // A line box of fixed height puts its baseline this far below its top.
        let bodyAscent = Self.bodyLine + Theme.paneBody.descender
        let titleAscent = Self.titleLine + Theme.paneTitle.descender
        titleRect = NSRect(x: left, y: top + titleBaseline - (titleHeight - Self.titleLine) - titleAscent,
                           width: Self.width, height: titleHeight + 4)
        lineRects = relative.map { NSRect(x: left, y: top + $0.0 - bodyAscent, width: Self.width, height: $0.1 + 4) }
        progressRect = progressTop.map { NSRect(x: ((bounds.width - 300) / 2).rounded(), y: top + $0, width: 300, height: 6) } ?? .zero
        if let buttonsTop {
            let widths = buttons.map { $0.fittingWidth(minimum: buttons.count > 1 && $0 === buttons.first ? 108 : 120) }
            var x = ((bounds.width - widths.reduce(0, +) - 12 * CGFloat(max(buttons.count - 1, 0))) / 2).rounded()
            for (button, width) in zip(buttons, widths) {
                button.frame = NSRect(x: x, y: top + buttonsTop, width: width, height: 32)
                x += width + 12
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let center = NSPoint(x: bounds.midX, y: symbolTop + 17)
        switch symbol {
        case let .glyph(glyph, color): glyph.draw(center: center, color: color)
        case let .image(image): Draw.image(image, center: center)
        }
        (title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin], attributes: Theme.paneTitleStyle.attributes)
        for (line, rect) in zip(lines, lineRects) {
            (line.text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                         attributes: Self.style(line).attributes)
        }
        if let progress {
            Draw.bar(progressRect, parts: [(CGFloat(progress), Theme.accentFill)], rest: Theme.storageFree)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { ([title] + lines.map(\.text)).joined(separator: "\n") }
}

// MARK: - List rows

/// A row of the list, drawn by hand in a single view: it is the table's row
/// view itself, with no cell views inside, so a visible row costs one view.
class RowView: NSTableRowView {
    var state = NSControl.StateValue.off
    var isEnabled = true
    var onToggle: (() -> Void)?
    /// Left edge of the tick box (set when configured, so it is known before the first draw).
    var boxX: CGFloat = 26
    /// Where a click counts as a click on the tick box.
    var boxArea: NSRect { NSRect(x: 0, y: 0, width: boxX + 18, height: bounds.height) }
    private var pressedBox = false

    override var isFlipped: Bool { true }

    /// A click on a row counts even when it is also the click that brings the popover to the front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Draws the tick box at `boxX`, vertically centred.
    func drawBox() {
        Draw.checkbox(at: NSPoint(x: boxX, y: ((bounds.height - 14) / 2).rounded()), state: state, enabled: isEnabled)
    }

    func toggleIfAllowed() {
        if isEnabled { onToggle?() }
    }

    /// Something else of the row was clicked.
    func clicked(at point: NSPoint, count: Int) {}

    override func mouseDown(with event: NSEvent) {
        pressedBox = boxArea.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if pressedBox {
            if boxArea.contains(point) { toggleIfAllowed() }
        } else {
            clicked(at: point, count: event.clickCount)
        }
        pressedBox = false
    }

    // The table must not paint selection, separators or its own backgrounds.
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    // VoiceOver and scripting see each row as one tick box.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityValue() -> Any? { state == .on ? 1 : (state == .mixed ? 2 : 0) }
    override func accessibilityPerformPress() -> Bool {
        toggleIfAllowed()
        return isEnabled
    }
}

/// 32 pt heading of a group (sticky while scrolling), with a box that ticks or clears its safe items.
final class GroupRow: RowView {
    static let reuse = NSUserInterfaceItemIdentifier("group")

    private var name = ""
    private var total = ""

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, total: String, state: NSControl.StateValue, enabled: Bool) {
        self.name = name
        self.total = total
        self.state = state
        isEnabled = enabled
        toolTip = enabled ? L("Marca ou desmarca tudo o que é sem risco neste grupo", "Ticks or clears everything safe in this group")
                          : L("Nada neste grupo pode ser marcado em bloco", "Nothing in this group can be ticked all at once")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Opaque behind the rounded bar, so rows scrolling under a sticky heading do not show.
        if isFloating {
            Theme.surface.setFill()
            bounds.fill()
        }
        Draw.fill(NSRect(x: 8, y: 0, width: bounds.width - 16, height: bounds.height), radius: 6, Theme.group)
        drawBox()
        Glyphs.folder.draw(center: NSPoint(x: 70, y: bounds.midY), color: Theme.primary)
        let left = Theme.groupSizeStyle.drawRight(total, right: bounds.width - 25.5, baseline: 20.5)
        Theme.groupTitleStyle.draw(name, x: 102, baseline: 20.5, width: left - 12 - 102)
    }

    /// The name is part of the tick box, as in a labelled one.
    override func clicked(at point: NSPoint, count: Int) {
        if point.x < bounds.width - 90 { toggleIfAllowed() }
    }

    override func accessibilityLabel() -> String? { "\(name), \(total)" }
}

/// One finding: tick box, icon, what it is and why it matters, size, and a way to see it in the Finder.
final class ItemRow: RowView {
    static let reuse = NSUserInterfaceItemIdentifier("item")

    private var title = ""
    private var size = ""
    private var risk = Risk.safe
    private var kind = ItemKind.cache
    private var indent: CGFloat = 0
    private var revealArea = NSRect.zero
    private(set) var detailText = ""
    var onReveal: (() -> Void)?
    var onCopyPath: (() -> Void)?

    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(item: Item, checked: Bool, implied: Bool) {
        indent = item.parentID == nil ? 0 : 22
        boxX = 26 + indent
        state = checked ? .on : .off
        isEnabled = item.risk != .blocked && !implied
        risk = item.risk
        kind = item.kind
        size = item.reclaimBytes > 0 ? Fmt.bytes(item.reclaimBytes) : "—"
        (title, detailText) = Self.texts(item, implied: implied)

        var tip = Fmt.tilde(item.path)
        let notes = item.notes.joined(separator: " · ")
        if !notes.isEmpty { tip += "\n" + sentenceCase(notes) }
        if let last = item.lastActivity { tip += L("\nÚltima atividade: ", "\nLast activity: ") + Fmt.age(last) }
        if item.apparentBytes != item.reclaimBytes {
            tip += L("\nOcupa \(Fmt.bytes(item.apparentBytes)) no Finder", "\nUses \(Fmt.bytes(item.apparentBytes)) in Finder")
        }
        if item.sharedBytes > 0 {
            tip += "\n+\(Fmt.bytes(item.sharedBytes)) " + L("compartilhados com outros itens: só saem quando todos forem limpos",
                                                      "shared with other items: only freed when all of them are cleaned")
        }
        switch item.risk {
        case .safe: break
        case .caution: tip += L("\nAtenção: marcar pede uma confirmação, há trabalho que seria perdido.",
                                "\nWarning: ticking asks for confirmation, there is work that would be lost.")
        case .blocked: tip += L("\nNão pode ser limpa: trancada com git worktree lock. Destranque-a no git para poder limpar.",
                                "\nCannot be cleaned: locked with git worktree lock. Unlock it in git to clean it.")
        }
        tip += L("\nClique duplo ou a lupa: mostrar no Finder.", "\nDouble-click or the magnifier: show in Finder.")
        toolTip = tip
        needsDisplay = true
    }

    /// Title and the line under it, in the guide's wording and sentence case.
    static func texts(_ item: Item, implied: Bool) -> (String, String) {
        var title = item.title
        var parts: [String] = []
        switch item.kind {
        case .dependencies where item.parentID == nil:
            // "node_modules · checkout principal" / "node_modules · ~/work/painel"
            let pieces = item.title.components(separatedBy: " · ")
            if pieces.count > 1, pieces[1].hasPrefix("~") || pieces[1].hasPrefix("/") {
                title = (item.path as NSString).lastPathComponent
                parts.append("node_modules")
            } else {
                title = pieces[0]
                parts += pieces.dropFirst()
            }
            parts += item.notes
        case .dependencies:
            title = sentenceCase(item.title)
            if implied {
                parts.append(L("vai junto com a worktree acima", "goes with the worktree above"))
            } else if item.notes.isEmpty {
                parts.append(L("a worktree fica; só as dependências saem", "the worktree stays; only the dependencies go"))
            } else {
                parts += item.notes
            }
        case .worktree:
            parts = item.notes.map { $0 == WorktreeNotes.locked ? L("worktree trancada", "locked worktree") : $0 }
        case .staleRecords, .cache:
            parts = item.notes
        }
        return (title, sentenceCase(parts.joined(separator: " · ")))
    }

    override func draw(_ dirtyRect: NSRect) {
        drawBox()
        let iconCenter = NSPoint(x: 70 + indent, y: bounds.midY)
        switch risk {
        case .caution:
            Draw.image(Glyphs.rowWarning, center: iconCenter)
        case .blocked:
            Glyphs.locked.draw(center: iconCenter, color: Theme.secondary)
        case .safe:
            let glyph: Glyph
            switch kind {
            case .worktree: glyph = Glyphs.worktree
            case .dependencies: glyph = Glyphs.dependencies
            case .staleRecords: glyph = Glyphs.records
            case .cache: glyph = Glyphs.cache
            }
            glyph.draw(center: iconCenter, color: Theme.primary)
        }

        let reveal = Glyphs.reveal
        let revealCenter = NSPoint(x: bounds.width - 33, y: bounds.midY)
        reveal.draw(center: revealCenter, color: Theme.secondary)
        revealArea = NSRect(x: revealCenter.x - 14, y: 0, width: 28, height: bounds.height)

        let muted = risk == .blocked
        let sizeLeft = (muted ? Theme.sizeMutedStyle : Theme.sizeStyle).drawRight(size, right: bounds.width - 58.5, baseline: 26.5)
        let left = 102 + indent
        let width = sizeLeft - 14 - left
        (muted ? Theme.rowTitleMutedStyle : Theme.rowTitleStyle).draw(title, x: left, baseline: 18.5, width: width)
        (risk == .caution ? Theme.rowRiskStyle : Theme.rowDetailStyle).draw(detailText, x: left, baseline: 34, width: width)
    }

    override func clicked(at point: NSPoint, count: Int) {
        if revealArea.contains(point) || count == 2 { onReveal?() }
    }

    /// Right click: made on the spot, like every other menu of the app.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: L("Mostrar no Finder", "Show in Finder"), action: #selector(revealChosen), keyEquivalent: "").target = self
        menu.addItem(withTitle: L("Copiar o caminho", "Copy the path"), action: #selector(copyChosen), keyEquivalent: "").target = self
        return menu
    }

    @objc private func revealChosen() { onReveal?() }

    @objc private func copyChosen() { onCopyPath?() }

    override func accessibilityLabel() -> String? { "\(title), \(detailText), \(size)" }
}

/// The popover's own content view: fixed size, flipped, draws nothing.
final class RootView: NSView {
    override var isFlipped: Bool { true }
}

/// Paints the guide's surface behind the whole popover, arrow included. It
/// sits in the popover's frame view, under the content, and is a plain
/// layer colour: no backing store, nothing drawn.
final class SurfaceBackdrop: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.surface.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
