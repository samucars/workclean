// Draws the app icon and writes an .iconset folder for `iconutil`.
// Usage: make-icon <output.iconset>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A four-pointed sparkle centred at `center`.
func sparkle(in context: CGContext, center: CGPoint, radius: CGFloat) {
    let waist = radius * 0.16
    let path = CGMutablePath()
    path.move(to: CGPoint(x: center.x, y: center.y + radius))
    for quarter in 1...4 {
        let angle = CGFloat(quarter) * .pi / 2 + .pi / 2
        let tip = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        let middle = angle - .pi / 4
        let control = CGPoint(x: center.x + cos(middle) * waist, y: center.y + sin(middle) * waist)
        path.addQuadCurve(to: tip, control: control)
    }
    path.closeSubpath()
    context.addPath(path)
    context.fillPath()
}

func icon(pixels: Int) -> CGImage {
    let size = CGFloat(pixels)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // The usual macOS shape: a rounded square with a margin around it.
    let inset = size * 0.1
    let tile = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let shape = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03,
                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
    context.addPath(shape)
    context.setFillColor(CGColor(srgbRed: 0.1, green: 0.5, blue: 0.8, alpha: 1))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let colors = [CGColor(srgbRed: 0.20, green: 0.80, blue: 0.72, alpha: 1),
                  CGColor(srgbRed: 0.11, green: 0.42, blue: 0.88, alpha: 1)] as CFArray
    let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY),
                               end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
    context.restoreGState()

    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    sparkle(in: context, center: CGPoint(x: size * 0.45, y: size * 0.46), radius: size * 0.27)
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
    sparkle(in: context, center: CGPoint(x: size * 0.71, y: size * 0.70), radius: size * 0.11)
    sparkle(in: context, center: CGPoint(x: size * 0.72, y: size * 0.30), radius: size * 0.065)
    return context.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon <output.iconset>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
// Up to 512 pixels: the 1024-pixel image alone would double the size of the app.
for points in [16, 32, 128, 256] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let url = folder.appendingPathComponent(name) as CFURL
        guard let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
            exit(1)
        }
        CGImageDestinationAddImage(destination, icon(pixels: points * scale), nil)
        guard CGImageDestinationFinalize(destination) else { exit(1) }
    }
}
