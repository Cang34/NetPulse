import Foundation
import AppKit
import CoreGraphics

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outputDir)
try fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> NSImage {
    let size = NSSize(width: pixelSize, height: pixelSize)
    let img = NSImage(size: size)
    img.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        img.unlockFocus()
        return img
    }

    let s = CGFloat(pixelSize)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS icon safe-area inset (~9.5%)
    let inset = s * 0.085
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.035, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    ctx.addPath(bgPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.05, green: 0.14, blue: 0.34, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // Diagonal rich gradient
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        NSColor(calibratedRed: 0.04, green: 0.13, blue: 0.32, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.06, green: 0.34, blue: 0.68, alpha: 1).cgColor,
        NSColor(calibratedRed: 0.04, green: 0.65, blue: 0.74, alpha: 1).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Subtle radial highlight
    let glowColors = [
        NSColor(calibratedRed: 0.28, green: 0.92, blue: 0.98, alpha: 0.22).cgColor,
        NSColor(calibratedRed: 0.28, green: 0.92, blue: 0.98, alpha: 0.0).cgColor
    ] as CFArray
    if let rad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        let center = CGPoint(x: s * 0.52, y: s * 0.56)
        ctx.drawRadialGradient(rad, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.44, options: [])
    }

    // Radar concentric rings
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.11).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    for rFrac in [0.18, 0.30, 0.42] {
        let r = s * rFrac
        ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    }

    // Crisp horizontal reference line
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.006))
    ctx.move(to: CGPoint(x: rect.minX + s * 0.06, y: s * 0.48))
    ctx.addLine(to: CGPoint(x: rect.maxX - s * 0.06, y: s * 0.48))
    ctx.strokePath()

    // Glowing network pulse waveform
    let pts: [(CGFloat, CGFloat)] = [
        (0.16, 0.48),
        (0.30, 0.48),
        (0.36, 0.36),
        (0.45, 0.74),
        (0.54, 0.27),
        (0.62, 0.59),
        (0.68, 0.48),
        (0.84, 0.48)
    ]

    let wavePath = CGMutablePath()
    for (idx, p) in pts.enumerated() {
        let pt = CGPoint(x: s * p.0, y: s * p.1)
        if idx == 0 { wavePath.move(to: pt) } else { wavePath.addLine(to: pt) }
    }

    // Outer cyan glow
    ctx.saveGState()
    ctx.addPath(wavePath)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(max(2.0, s * 0.068))
    ctx.setStrokeColor(NSColor(calibratedRed: 0.25, green: 0.95, blue: 1.0, alpha: 0.35).cgColor)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp white main stroke
    ctx.saveGState()
    ctx.addPath(wavePath)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(max(1.5, s * 0.044))
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.strokePath()
    ctx.restoreGState()

    // Emerald terminal node dot (representing clean direct bypass endpoint)
    let dotCenter = CGPoint(x: s * 0.80, y: s * 0.48)
    let dotR = s * 0.048
    ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.90, blue: 0.56, alpha: 1.0).cgColor)
    ctx.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokeEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

    // Subtle glass rim
    ctx.addPath(bgPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    ctx.restoreGState()
    img.unlockFocus()
    return img
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let image = renderIcon(pixelSize: px)
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { continue }
    rep.size = NSSize(width: px, height: px)
    if let png = rep.representation(using: .png, properties: [:]) {
        let outPath = "\(outputDir)/\(filename)"
        try png.write(to: URL(fileURLWithPath: outPath))
    }
}
print("Iconset generated at \(outputDir)")
