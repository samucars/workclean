import AppKit

/// The WorkClean "w" mark, drawn from code: no image file is read and
/// nothing is kept in memory beyond the small images AppKit caches per scale.
///
/// The geometry is a trace of the guide's 180 px mark: one monoline stroke
/// with round ends (three strokes slanted about 11°, two bowls meeting at the
/// baseline) plus the dot. It is written in that 180-unit grid, y down, and
/// mapped onto the requested rectangle.
enum BrandMark {
    /// Side of the square the mark is centred in, in grid units. The mark is
    /// about 158 units wide, so it fills 86% of the width: a little margin
    /// keeps it the size of the system's own menu bar symbols at 18 pt.
    private static let side: CGFloat = 184
    /// Point of the grid placed at the centre of the rectangle: the middle of
    /// the mark's bounds, nudged towards its heavy lower-left body so it looks
    /// centred rather than measures centred.
    private static let center = CGPoint(x: 93.5, y: 88.5)
    private static let stroke: CGFloat = 24.9

    /// The mark (stroke and dot) as one fillable path (non-zero winding),
    /// centred in `rect` (y grows upward, as in Core Graphics).
    static func path(in rect: CGRect) -> CGPath {
        let spine = CGMutablePath()
        // Left stroke, first bowl, up the middle stroke.
        spine.move(to: CGPoint(x: 42.4, y: 43.4))
        spine.addLine(to: CGPoint(x: 28.5, y: 112.6))
        spine.addCurve(to: CGPoint(x: 50.7, y: 140.3),
                       control1: CGPoint(x: 26.3, y: 123.6), control2: CGPoint(x: 30.0, y: 140.3))
        spine.addCurve(to: CGPoint(x: 86.4, y: 107.9),
                       control1: CGPoint(x: 54.5, y: 140.3), control2: CGPoint(x: 81.0, y: 135.3))
        spine.addLine(to: CGPoint(x: 96.9, y: 55.8))
        // Down the middle stroke again, second bowl, up the short right stroke.
        spine.move(to: CGPoint(x: 96.9, y: 55.8))
        spine.addLine(to: CGPoint(x: 86.4, y: 107.9))
        spine.addCurve(to: CGPoint(x: 109.1, y: 140.1),
                       control1: CGPoint(x: 82.7, y: 126.5), control2: CGPoint(x: 87.6, y: 140.1))
        spine.addCurve(to: CGPoint(x: 142.1, y: 112.3),
                       control1: CGPoint(x: 122.4, y: 140.1), control2: CGPoint(x: 139.1, y: 124.1))
        spine.addLine(to: CGPoint(x: 147.0, y: 93.3))

        // One stroking call for both pieces, so their overlap fills cleanly.
        let mark = CGMutablePath()
        mark.addPath(spine.copy(strokingWithWidth: stroke, lineCap: .round, lineJoin: .round, miterLimit: 4))
        mark.addEllipse(in: CGRect(x: 157.2 - 17.2, y: 39.0 - 17.2, width: 34.4, height: 34.4))

        let scale = min(rect.width, rect.height) / side
        var transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: -scale)
            .translatedBy(x: -center.x, y: -center.y)
        return mark.copy(using: &transform) ?? mark
    }

    /// The mark as an image `side` points square. With no colour it is a
    /// template image (the menu bar tints it); otherwise it is filled with
    /// `color`, which may be a dynamic colour: it is resolved at draw time.
    static func image(side: CGFloat, color: NSColor? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path(in: rect))
            context.setFillColor((color ?? .black).cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = color == nil
        image.accessibilityDescription = "WorkClean"
        return image
    }
}
