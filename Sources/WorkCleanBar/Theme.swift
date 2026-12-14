import AppKit

/// Colours and fonts of the popover, from the brand guide.
///
/// Every colour is dynamic: it resolves when it is drawn, for light, dark and
/// both "Increase Contrast" variants, so nothing has to be rebuilt when the
/// appearance changes. All of it is created once, on first use.
enum Theme {
    private static let appearances: [NSAppearance.Name] = [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ]

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// light, dark, light with more contrast, dark with more contrast.
    private static func color(_ name: String, _ light: UInt32, _ dark: UInt32,
                              _ lightHC: UInt32, _ darkHC: UInt32) -> NSColor {
        let variants = (rgb(light), rgb(dark), rgb(lightHC), rgb(darkHC))
        return NSColor(name: "workclean." + name) { appearance in
            switch appearance.bestMatch(from: appearances) {
            case .darkAqua?: return variants.1
            case .accessibilityHighContrastAqua?: return variants.2
            case .accessibilityHighContrastDarkAqua?: return variants.3
            default: return variants.0
            }
        }
    }

    // MARK: Colours

    static let surface = color("surface", 0xFAF9FE, 0x23212C, 0xFFFFFF, 0x121117)
    static let group = color("group", 0xEEEBF7, 0x34313F, 0xEAE7F7, 0x24212D)
    static let primary = color("primary", 0x19172F, 0xF7F6FF, 0x100D20, 0xFFFFFF)
    static let secondary = color("secondary", 0x5D586F, 0xC1BDCF, 0x39334F, 0xE0DDEE)
    static let divider = color("divider", 0xDCD7E9, 0x494555, 0x82799B, 0x9A93AF)
    static let controlBorder = color("controlBorder", 0x807C92, 0x918B9F, 0x53476C, 0xC7BFDE)
    static let brand = color("brand", 0x503BD9, 0xB8ADFF, 0x352298, 0xDDD8FF)
    static let accentFill = color("accentFill", 0x6234DB, 0x7440E5, 0x4320AB, 0x5C2BCB)
    static let onAccent = color("onAccent", 0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFFFFFF)
    static let activeSurface = color("activeSurface", 0xE7DEFF, 0xCCB9FF, 0xDDD1FF, 0xE3D9FF)
    static let activeText = color("activeText", 0x4822AF, 0x30137E, 0x260868, 0x200854)
    static let storageUsed = color("storageUsed", 0x938EA6, 0x918C9E, 0x635977, 0xCAC2DC)
    static let storageFree = color("storageFree", 0xE2DFEB, 0x484454, 0xEFECF6, 0x383442)
    static let riskText = color("riskText", 0xA34200, 0xFFB45C, 0x7A2C00, 0xFFD395)
    /// Fill of the button that deletes (white text on it in every appearance).
    static let destructive = color("destructive", 0xC12932, 0xC12932, 0x9E1B22, 0xA3202A)
    /// The "!" inside the orange warning triangle, the same in every appearance.
    static let warningInk = rgb(0x1B1830)

    /// Disabled tick boxes and the main button while there is nothing to clean.
    static let controlBorderDisabled = controlBorder.withAlphaComponent(0.45)
    static let accentDisabled = accentFill.withAlphaComponent(0.45)
    static let onAccentDisabled = onAccent.withAlphaComponent(0.75)
    /// Darkens a button while it is pressed.
    static let pressedOverlay = NSColor(white: 0, alpha: 0.12)

    // MARK: Fonts (tabular digits wherever sizes are shown)

    static let appName = NSFont.systemFont(ofSize: 17, weight: .semibold)
    static let headerTime = NSFont.systemFont(ofSize: 13)
    static let bigTotal = NSFont.monospacedDigitSystemFont(ofSize: 28, weight: .bold)
    static let caption = NSFont.systemFont(ofSize: 12)
    static let volume = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let segment = NSFont.systemFont(ofSize: 13)
    static let segmentSelected = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let rowTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let rowDetail = NSFont.systemFont(ofSize: 11)
    static let size = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let footerTotal = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
    static let footerCount = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let mainButton = NSFont.systemFont(ofSize: 14, weight: .bold)
    static let paneButton = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let paneTitle = NSFont.systemFont(ofSize: 16.5, weight: .semibold)
    static let paneBody = NSFont.systemFont(ofSize: 12.5)
    static let paneBold = NSFont.systemFont(ofSize: 12.5, weight: .bold)
}

/// Ready-made text attributes: one dictionary per style, made once. The
/// colours inside are the dynamic ones above, so a style never goes stale.
struct TextStyle {
    let font: NSFont
    let attributes: [NSAttributedString.Key: Any]

    init(_ font: NSFont, _ color: NSColor, alignment: NSTextAlignment = .left, lineHeight: CGFloat? = nil,
         wraps: Bool = false, cutsMiddle: Bool = false) {
        self.font = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = wraps ? .byWordWrapping : (cutsMiddle ? .byTruncatingMiddle : .byTruncatingTail)
        if let lineHeight {
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
        }
        attributes = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    func width(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: attributes).width)
    }

    /// One line with its baseline at `baseline`, cut with "…" past `width`.
    func draw(_ text: String, x: CGFloat, baseline: CGFloat, width: CGFloat = 10_000) {
        guard width > 0, !text.isEmpty else { return }
        let top = baseline - ceil(font.ascender)
        (text as NSString).draw(in: NSRect(x: x, y: top, width: width, height: ceil(font.ascender - font.descender) + 2),
                                withAttributes: attributes)
    }

    /// One line ending at `right`; returns where it starts.
    @discardableResult
    func drawRight(_ text: String, right: CGFloat, baseline: CGFloat) -> CGFloat {
        let width = width(text)
        draw(text, x: right - width, baseline: baseline, width: width + 1)
        return right - width
    }
}

extension Theme {
    static let appNameStyle = TextStyle(appName, primary)
    static let headerTimeStyle = TextStyle(headerTime, secondary)
    static let headerFailedStyle = TextStyle(headerTime, riskText)
    static let bigTotalStyle = TextStyle(bigTotal, primary)
    static let captionStyle = TextStyle(caption, secondary)
    static let volumeStyle = TextStyle(volume, primary)
    static let segmentStyle = TextStyle(segment, primary)
    static let segmentSelectedStyle = TextStyle(segmentSelected, activeText)
    static let groupTitleStyle = TextStyle(rowTitle, primary)
    static let groupSizeStyle = TextStyle(size, secondary)
    static let rowTitleStyle = TextStyle(rowTitle, primary)
    static let rowTitleMutedStyle = TextStyle(rowTitle, secondary)
    static let rowDetailStyle = TextStyle(rowDetail, secondary)
    static let rowRiskStyle = TextStyle(rowDetail, riskText)
    static let sizeStyle = TextStyle(size, primary)
    static let sizeMutedStyle = TextStyle(size, secondary)
    static let footerTotalStyle = TextStyle(footerTotal, primary)
    static let footerCountStyle = TextStyle(footerCount, secondary)
    static let mainButtonStyle = TextStyle(mainButton, onAccent, alignment: .center)
    static let mainButtonDisabledStyle = TextStyle(mainButton, onAccentDisabled, alignment: .center)
    static let paneButtonStyle = TextStyle(paneButton, primary, alignment: .center)
    static let paneButtonOnFillStyle = TextStyle(paneButton, onAccent, alignment: .center)
    static let paneTitleStyle = TextStyle(paneTitle, primary, alignment: .center, lineHeight: 22, wraps: true)
    static let paneBodyStyle = TextStyle(paneBody, secondary, alignment: .center, lineHeight: 20, wraps: true)
    static let panePathStyle = TextStyle(paneBody, secondary, alignment: .center, lineHeight: 20, cutsMiddle: true)
    static let paneRiskStyle = TextStyle(paneBold, riskText, alignment: .center, lineHeight: 20, wraps: true)
}
