import AppKit
import WorkCleanCore

enum Views {
    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func smallButton(_ title: String, id: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.bezelStyle = .inline
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        return button
    }

    static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    static func pin(_ view: NSView, to container: NSView) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    static func symbol(_ name: String, size: CGFloat, tint: NSColor? = nil) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
        let view = NSImageView(image: image ?? NSImage())
        view.contentTintColor = tint ?? .secondaryLabelColor
        return view
    }

    /// A screen that takes the place of the list: a symbol, a title, a text,
    /// maybe a progress bar, and buttons.
    static func pane(symbol name: String, tint: NSColor? = nil, title: String, text: String, progress: Bool = false,
                     buttons: [NSButton]) -> (view: NSView, text: NSTextField, progress: NSProgressIndicator?) {
        let width: CGFloat = 420
        let titleLabel = NSTextField(wrappingLabelWithString: title)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.isSelectable = false
        titleLabel.preferredMaxLayoutWidth = width
        let textLabel = NSTextField(wrappingLabelWithString: text)
        textLabel.font = .systemFont(ofSize: 12)
        textLabel.textColor = .secondaryLabelColor
        textLabel.isSelectable = false
        textLabel.preferredMaxLayoutWidth = width

        var views: [NSView] = [symbol(name, size: 30, tint: tint), titleLabel, textLabel]
        var bar: NSProgressIndicator?
        if progress {
            let indicator = NSProgressIndicator()
            indicator.style = .bar
            indicator.isIndeterminate = false
            indicator.widthAnchor.constraint(equalToConstant: width).isActive = true
            views.append(indicator)
            bar = indicator
        }
        if !buttons.isEmpty {
            let row = NSStackView(views: buttons)
            row.spacing = 12
            views.append(row)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        textLabel.widthAnchor.constraint(equalToConstant: width).isActive = true

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 12),
        ])
        return (container, textLabel, bar)
    }
}

/// A row of the list, drawn by hand in a single view.
///
/// Built from text fields, buttons and stack views, a dozen visible rows cost
/// about 3 MB that never went back after the popover closed; drawn like this
/// they cost a fraction of it. The tick box is a shared button cell stamped
/// where needed, the way tables worked before they held views.
class RowView: NSView {
    private static let box: NSButtonCell = {
        let cell = NSButtonCell()
        cell.setButtonType(.switch)
        cell.title = ""
        cell.allowsMixedState = true
        return cell
    }()

    static func attributes(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                           digits: Bool = false, alignment: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        return [
            .font: digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
    }

    /// A symbol in fixed colours (the first one is for its inner detail, when it has one).
    static func symbol(_ name: String, colors: [NSColor]) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                .applying(.init(paletteColors: colors)))
    }

    var state = NSControl.StateValue.off
    var isEnabled = true
    var onToggle: (() -> Void)?
    /// Where a click counts as a click on the tick box (set while drawing).
    private(set) var boxArea = NSRect.zero
    private var pressedBox = false

    override var isFlipped: Bool { true }

    /// A click on a row counts even when it is also the click that brings the popover to the front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Draws the tick box at `x`, vertically centred; returns where the next thing starts.
    func drawBox(x: CGFloat) -> CGFloat {
        let side: CGFloat = 18
        let frame = NSRect(x: x, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        Self.box.state = state
        Self.box.isEnabled = isEnabled
        Self.box.draw(withFrame: frame, in: self)
        boxArea = NSRect(x: 0, y: 0, width: frame.maxX + 4, height: bounds.height)
        return frame.maxX + 6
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

/// Heading of a group, with a box that ticks or clears its safe items.
final class GroupCell: RowView {
    static let reuse = NSUserInterfaceItemIdentifier("group")
    private static let nameStyle = attributes(size: 12, weight: .semibold, color: .labelColor)
    private static let totalStyle = attributes(size: 11, color: .secondaryLabelColor, digits: true, alignment: .right)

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
        toolTip = enabled ? "Marca ou desmarca tudo o que é sem risco neste grupo" : "Nada neste grupo pode ser marcado em bloco"
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let left = drawBox(x: 12)
        let totalWidth = ceil((total as NSString).size(withAttributes: Self.totalStyle).width)
        let right = bounds.width - 14
        (total as NSString).draw(in: NSRect(x: right - totalWidth, y: 7, width: totalWidth, height: 14),
                                 withAttributes: Self.totalStyle)
        (name as NSString).draw(in: NSRect(x: left, y: 6, width: max(right - totalWidth - 10 - left, 0), height: 16),
                                withAttributes: Self.nameStyle)
    }

    /// The name is part of the tick box, as in a labelled one.
    override func clicked(at point: NSPoint, count: Int) {
        if point.x < bounds.width - 90 { toggleIfAllowed() }
    }

    override func accessibilityLabel() -> String? { "\(name), \(total)" }
}

/// One finding: tick box, what it is and why it matters, size and age, and a way to see it in the Finder.
final class ItemCell: RowView {
    static let reuse = NSUserInterfaceItemIdentifier("item")
    private static let titleStyle = attributes(size: 13, color: .labelColor)
    private static let detailStyle = attributes(size: 11, color: .secondaryLabelColor)
    private static let warningStyle = attributes(size: 11, color: .systemOrange)
    private static let sizeStyle = attributes(size: 12, color: .labelColor, digits: true, alignment: .right)
    private static let ageStyle = attributes(size: 10, color: .tertiaryLabelColor, alignment: .right)
    private static let revealImage = symbol("magnifyingglass", colors: [.tertiaryLabelColor])
    private static let riskyImage = symbol("exclamationmark.triangle.fill", colors: [.white, .systemOrange])
    private static let lockedImage = symbol("lock.fill", colors: [.secondaryLabelColor])

    private var title = ""
    private var size = ""
    private var age = ""
    private var risk = Risk.safe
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
        state = checked ? .on : .off
        isEnabled = item.risk != .blocked && !implied
        risk = item.risk
        title = item.title
        size = item.reclaimBytes > 0 ? Fmt.bytes(item.reclaimBytes) : "—"
        age = item.lastActivity.map { Fmt.age($0) } ?? ""

        var notes = item.notes.joined(separator: " · ")
        switch item.risk {
        case .safe:
            if implied {
                notes = "vai junto com a worktree acima"
            } else if item.parentID != nil, notes.isEmpty {
                notes = "a worktree fica; só as dependências saem"
            }
        case .caution:
            notes = "Atenção: " + notes
        case .blocked:
            notes = "Não pode ser limpa: " + notes
        }
        detailText = notes

        var tip = Fmt.tilde(item.path)
        if !notes.isEmpty { tip += "\n" + notes }
        if item.apparentBytes != item.reclaimBytes { tip += "\nOcupa \(Fmt.bytes(item.apparentBytes)) no Finder" }
        if item.sharedBytes > 0 {
            tip += "\n+\(Fmt.bytes(item.sharedBytes)) compartilhados com outros itens: só saem quando todos forem limpos"
        }
        switch item.risk {
        case .safe: break
        case .caution: tip += "\nMarcar pede uma confirmação: há trabalho que seria perdido."
        case .blocked: tip += "\nTrancada com git worktree lock: destranque-a no git para poder limpar."
        }
        tip += "\nClique duplo ou a lupa: mostrar no Finder."
        toolTip = tip
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var left = drawBox(x: 12 + indent)
        if let mark = risk == .caution ? Self.riskyImage : (risk == .blocked ? Self.lockedImage : nil) {
            let side = mark.size
            mark.draw(in: NSRect(x: left, y: ((bounds.height - side.height) / 2).rounded(), width: side.width, height: side.height))
            left += side.width + 6
        }
        left += 2

        var right = bounds.width - 10
        if let image = Self.revealImage {
            let side = image.size
            let frame = NSRect(x: right - side.width, y: ((bounds.height - side.height) / 2).rounded(),
                               width: side.width, height: side.height)
            // The whole view is flipped; images are not drawn upside down when told so.
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            revealArea = frame.insetBy(dx: -6, dy: -10)
            right = frame.minX - 10
        }
        let figures = max(ceil((size as NSString).size(withAttributes: Self.sizeStyle).width),
                          ceil((age as NSString).size(withAttributes: Self.ageStyle).width))
        (size as NSString).draw(in: NSRect(x: right - figures, y: 5, width: figures, height: 16), withAttributes: Self.sizeStyle)
        (age as NSString).draw(in: NSRect(x: right - figures, y: 23, width: figures, height: 13), withAttributes: Self.ageStyle)

        let width = max(right - figures - 10 - left, 0)
        (title as NSString).draw(in: NSRect(x: left, y: 4, width: width, height: 17), withAttributes: Self.titleStyle)
        (detailText as NSString).draw(in: NSRect(x: left, y: 22, width: width, height: 14),
                                      withAttributes: risk == .caution ? Self.warningStyle : Self.detailStyle)
    }

    override func clicked(at point: NSPoint, count: Int) {
        if revealArea.contains(point) || count == 2 { onReveal?() }
    }

    /// Right click: made on the spot, like every other menu of the app.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Mostrar no Finder", action: #selector(revealChosen), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copiar o caminho", action: #selector(copyChosen), keyEquivalent: "").target = self
        return menu
    }

    @objc private func revealChosen() { onReveal?() }

    @objc private func copyChosen() { onCopyPath?() }

    override func accessibilityLabel() -> String? { "\(title), \(detailText), \(size)" }
}
