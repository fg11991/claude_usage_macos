import AppKit

// Renders a simple app icon (gauge glyph on a clay-orange rounded square) into an
// .iconset directory at all required sizes. Run, then iconutil turns it into .icns.

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "./AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func render(size: Int) -> Data? {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else { image.unlockFocus(); return nil }

    // Background: rounded square with a vertical gradient.
    let inset = s * 0.06
    let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = (s - 2 * inset) * 0.225
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    path.addClip()
    let top = NSColor(calibratedRed: 0.85, green: 0.46, blue: 0.34, alpha: 1)     // clay
    let bottom = NSColor(calibratedRed: 0.72, green: 0.34, blue: 0.24, alpha: 1)
    let gradient = NSGradient(starting: top, ending: bottom)
    gradient?.draw(in: path, angle: -90)

    // Gauge glyph, white, centered.
    let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg) {
        let tinted = NSImage(size: symbol.size)
        tinted.lockFocus()
        NSColor.white.set()
        let r = CGRect(origin: .zero, size: symbol.size)
        symbol.draw(in: r)
        r.fill(using: .sourceAtop)
        tinted.unlockFocus()
        let gw = symbol.size.width, gh = symbol.size.height
        let gr = CGRect(x: (s - gw) / 2, y: (s - gh) / 2, width: gw, height: gh)
        tinted.draw(in: gr)
    }

    image.unlockFocus()
    _ = ctx
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return nil }
    return png
}

// name -> pixel size
let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for (name, px) in variants {
    if let data = render(size: px) {
        try? data.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
    }
}
print("wrote iconset to \(outDir)")
