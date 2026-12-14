// Downscales the brand guide's app icon into an .iconset folder for `iconutil`.
// Usage: make-icon <AppIcon-1024.png> <output.iconset>
//
// The artwork (assets/AppIcon-1024.png) already has the macOS grid, margin
// and shadow baked in, so it is only resized: halving step by step from 1024
// pixels with high-quality interpolation, which keeps the small sizes sharper
// than one big jump.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Which images go in, and why. The guide budgets about 197 KB for the icon
// (plus the W glyph, which here is code and costs nothing). Measured PNG sizes:
// 16 px 0.8 KB, 32 px 2 KB, 64 px 5.5 KB, 128 px 16 KB, 256 px 49 KB,
// 512 px 148 KB, 1024 px 286 KB. ImageIO already tries every PNG filter, so
// only leaving images out makes the file smaller, and iconutil stores the same
// pixel size twice when two slots share it (128@2x and 256 are both 256 px).
// So: every small size Finder, Spotlight and menus ask for, plus one 512-pixel
// image for large Finder and Launchpad icons (about 175 KB in all). The system
// derives 256 pixels from 512 and 1024 pixels would almost double the file.
let slots: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128),
    ("icon_256x256@2x", 512),
]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-icon: \(message)\n".utf8))
    exit(1)
}

func resized(_ image: CGImage, to pixels: Int) -> CGImage {
    let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("could not make a \(pixels)-pixel canvas") }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    guard let result = context.makeImage() else { fail("could not resize to \(pixels) pixels") }
    return result
}

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-icon <AppIcon-1024.png> <output.iconset>\n".utf8))
    exit(2)
}
let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
guard let source = CGImageSourceCreateWithURL(sourceURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      artwork.width == artwork.height, artwork.width >= 512
else { fail("\(CommandLine.arguments[1]) is not a square image of at least 512 pixels") }

let folder = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

// Every size from the next larger one: 512 from the artwork, then 256, ... 16.
var bySize: [Int: CGImage] = [:]
var current = artwork
var pixels = 512
while pixels >= 16 {
    current = resized(current, to: pixels)
    bySize[pixels] = current
    pixels /= 2
}

for slot in slots {
    guard let image = bySize[slot.pixels] else { fail("no \(slot.pixels)-pixel image") }
    let url = folder.appendingPathComponent(slot.name + ".png") as CFURL
    guard let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        fail("could not write \(slot.name).png")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("could not write \(slot.name).png") }
}
