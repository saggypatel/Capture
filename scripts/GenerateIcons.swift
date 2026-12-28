import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Generates Capture's original app icon (AppIcon.icns) and matching template menu-bar icon.
// Usage: GenerateIcons <resources-dir> [preview-dir]

let arguments = CommandLine.arguments
let fileManager = FileManager.default
let resourcesDir = URL(fileURLWithPath: arguments.count > 1 ? arguments[1] : "Resources", isDirectory: true)
let previewDir = arguments.count > 2 ? URL(fileURLWithPath: arguments[2], isDirectory: true) : nil

try fileManager.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
if let previewDir {
    try fileManager.createDirectory(at: previewDir, withIntermediateDirectories: true)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

func makeContext(pixelSize: Int, logicalSize: CGFloat) -> CGContext {
    let context = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: bitmapInfo
    )!
    let scale = CGFloat(pixelSize) / logicalSize
    context.scaleBy(x: scale, y: scale)
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    return context
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "GenerateIcons", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create PNG destination"])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "GenerateIcons", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not write \(url.path)"])
    }
}

func scaled(_ image: CGImage, to size: Int) -> CGImage {
    if image.width == size { return image }
    let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: bitmapInfo
    )!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return context.makeImage()!
}

func addBracket(
    to path: CGMutablePath,
    start: CGPoint,
    approach: CGPoint,
    corner: CGPoint,
    afterCorner: CGPoint,
    end: CGPoint
) {
    path.move(to: start)
    path.addLine(to: approach)
    path.addQuadCurve(to: afterCorner, control: corner)
    path.addLine(to: end)
}

// MARK: - App icon (1024 x 1024 artboard, origin bottom-left)

func drawAppIcon(in context: CGContext) {
    let iconRect = CGRect(x: 92, y: 92, width: 840, height: 840)
    let iconPath = CGPath(roundedRect: iconRect, cornerWidth: 190, cornerHeight: 190, transform: nil)

    // Soft drop shadow under the rounded square.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: color(0.02, 0.10, 0.32, 0.35))
    context.addPath(iconPath)
    context.setFillColor(color(0.08, 0.28, 0.80))
    context.fillPath()
    context.restoreGState()

    // Background gradient with a light source at the top-left.
    context.saveGState()
    context.addPath(iconPath)
    context.clip()

    let background = CGGradient(
        colorsSpace: sRGB,
        colors: [color(0.40, 0.78, 1.0), color(0.19, 0.53, 0.97), color(0.09, 0.32, 0.87)] as CFArray,
        locations: [0.0, 0.5, 1.0]
    )!
    context.drawLinearGradient(
        background,
        start: CGPoint(x: 512, y: iconRect.maxY),
        end: CGPoint(x: 512, y: iconRect.minY),
        options: []
    )

    let glow = CGGradient(
        colorsSpace: sRGB,
        colors: [color(1, 1, 1, 0.30), color(1, 1, 1, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    context.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 330, y: 830),
        startRadius: 0,
        endCenter: CGPoint(x: 330, y: 830),
        endRadius: 540,
        options: []
    )

    let shade = CGGradient(
        colorsSpace: sRGB,
        colors: [color(0.0, 0.05, 0.22, 0.0), color(0.0, 0.05, 0.22, 0.22)] as CFArray,
        locations: [0.55, 1.0]
    )!
    context.drawLinearGradient(
        shade,
        start: CGPoint(x: 512, y: iconRect.maxY),
        end: CGPoint(x: 512, y: iconRect.minY),
        options: []
    )

    let rimRect = iconRect.insetBy(dx: 4, dy: 4)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.addPath(rimPath)
    context.setStrokeColor(color(1, 1, 1, 0.26))
    context.setLineWidth(8)
    context.strokePath()

    context.restoreGState()

    // Viewfinder corner brackets.
    let left: CGFloat = 252, right: CGFloat = 772, top: CGFloat = 772, bottom: CGFloat = 252
    let arm: CGFloat = 132, cornerRadius: CGFloat = 46, bracketWidth: CGFloat = 58

    let brackets = CGMutablePath()
    addBracket(
        to: brackets,
        start: CGPoint(x: left + arm, y: top),
        approach: CGPoint(x: left + cornerRadius, y: top),
        corner: CGPoint(x: left, y: top),
        afterCorner: CGPoint(x: left, y: top - cornerRadius),
        end: CGPoint(x: left, y: top - arm)
    )
    addBracket(
        to: brackets,
        start: CGPoint(x: right - arm, y: top),
        approach: CGPoint(x: right - cornerRadius, y: top),
        corner: CGPoint(x: right, y: top),
        afterCorner: CGPoint(x: right, y: top - cornerRadius),
        end: CGPoint(x: right, y: top - arm)
    )
    addBracket(
        to: brackets,
        start: CGPoint(x: left + arm, y: bottom),
        approach: CGPoint(x: left + cornerRadius, y: bottom),
        corner: CGPoint(x: left, y: bottom),
        afterCorner: CGPoint(x: left, y: bottom + cornerRadius),
        end: CGPoint(x: left, y: bottom + arm)
    )
    addBracket(
        to: brackets,
        start: CGPoint(x: right - arm, y: bottom),
        approach: CGPoint(x: right - cornerRadius, y: bottom),
        corner: CGPoint(x: right, y: bottom),
        afterCorner: CGPoint(x: right, y: bottom + cornerRadius),
        end: CGPoint(x: right, y: bottom + arm)
    )

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: color(0.0, 0.06, 0.25, 0.30))
    context.addPath(brackets)
    context.setStrokeColor(color(1, 1, 1, 0.98))
    context.setLineWidth(bracketWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
    context.restoreGState()

    // Dashed selection marquee inside the viewfinder.
    let innerRect = CGRect(x: 334, y: 334, width: 356, height: 356)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 54, cornerHeight: 54, transform: nil)

    context.addPath(innerPath)
    context.setFillColor(color(1, 1, 1, 0.10))
    context.fillPath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0.0, 0.06, 0.25, 0.22))
    context.addPath(innerPath)
    context.setStrokeColor(color(1, 1, 1, 0.95))
    context.setLineWidth(24)
    context.setLineDash(phase: 0, lengths: [42, 31])
    context.setLineCap(.round)
    context.strokePath()
    context.restoreGState()
}

// MARK: - Menu bar template icon (18 x 18 artboard, origin bottom-left)

func drawMenuBarIcon(in context: CGContext, ink: CGColor = color(0, 0, 0, 1)) {
    let left: CGFloat = 2.6, right: CGFloat = 15.4, top: CGFloat = 15.4, bottom: CGFloat = 2.6
    let arm: CGFloat = 3.8, cornerRadius: CGFloat = 1.5, bracketWidth: CGFloat = 1.7

    let brackets = CGMutablePath()
    addBracket(
        to: brackets,
        start: CGPoint(x: left + arm, y: top),
        approach: CGPoint(x: left + cornerRadius, y: top),
        corner: CGPoint(x: left, y: top),
        afterCorner: CGPoint(x: left, y: top - cornerRadius),
        end: CGPoint(x: left, y: top - arm)
    )
    addBracket(
        to: brackets,
        start: CGPoint(x: right - arm, y: top),
        approach: CGPoint(x: right - cornerRadius, y: top),
        corner: CGPoint(x: right, y: top),
        afterCorner: CGPoint(x: right, y: top - cornerRadius),
        end: CGPoint(x: right, y: top - arm)
    )
    addBracket(
        to: brackets,
        start: CGPoint(x: left + arm, y: bottom),
        approach: CGPoint(x: left + cornerRadius, y: bottom),
        corner: CGPoint(x: left, y: bottom),
        afterCorner: CGPoint(x: left, y: bottom + cornerRadius),
        end: CGPoint(x: left, y: bottom + arm)
    )
    addBracket(
        to: brackets,
        start: CGPoint(x: right - arm, y: bottom),
        approach: CGPoint(x: right - cornerRadius, y: bottom),
        corner: CGPoint(x: right, y: bottom),
        afterCorner: CGPoint(x: right, y: bottom + cornerRadius),
        end: CGPoint(x: right, y: bottom + arm)
    )

    context.addPath(brackets)
    context.setStrokeColor(ink)
    context.setLineWidth(bracketWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    let innerRect = CGRect(x: 6.0, y: 6.0, width: 6.0, height: 6.0)
    let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil)
    context.addPath(innerPath)
    context.setFillColor(color(0, 0, 0, 0.18))
    context.fillPath()

    context.addPath(innerPath)
    context.setStrokeColor(ink)
    context.setLineWidth(1.15)
    context.setLineDash(phase: 0, lengths: [1.55, 1.35])
    context.setLineCap(.round)
    context.strokePath()
    context.setLineDash(phase: 0, lengths: [])
}

// MARK: - Rendering and packaging

func renderAppIconMaster() -> CGImage {
    let context = makeContext(pixelSize: 1024, logicalSize: 1024)
    drawAppIcon(in: context)
    return context.makeImage()!
}

func renderMenuBarIcon(pixelSize: Int, ink: CGColor = color(0, 0, 0, 1)) -> CGImage {
    let context = makeContext(pixelSize: pixelSize, logicalSize: 18)
    drawMenuBarIcon(in: context, ink: ink)
    return context.makeImage()!
}

let master = renderAppIconMaster()

var iconCache: [Int: CGImage] = [1024: master]
func iconImage(_ size: Int) -> CGImage {
    if let cached = iconCache[size] { return cached }
    let image = scaled(master, to: size)
    iconCache[size] = image
    return image
}

// AppIcon.iconset
let iconsetURL = resourcesDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? fileManager.removeItem(at: iconsetURL)
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let iconSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, size) in iconSpecs {
    try writePNG(iconImage(size), to: iconsetURL.appendingPathComponent(name))
}

let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["--convert", "icns", "--output", icnsURL.path, iconsetURL.path]
let errorPipe = Pipe()
iconutil.standardError = errorPipe
iconutil.standardOutput = errorPipe
try iconutil.run()
iconutil.waitUntilExit()
if iconutil.terminationStatus != 0 {
    let message = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    FileHandle.standardError.write(Data("iconutil failed (\(iconutil.terminationStatus)): \(message)\n".utf8))
    exit(1)
}
try? fileManager.removeItem(at: iconsetURL)

// Menu bar template icons (1x, 2x, 3x).
for (suffix, size) in [("", 18), ("@2x", 36), ("@3x", 54)] {
    try writePNG(renderMenuBarIcon(pixelSize: size), to: resourcesDir.appendingPathComponent("MenuBarIcon\(suffix).png"))
}

// Optional previews for inspection, kept out of the app bundle.
if let previewDir {
    try writePNG(master, to: previewDir.appendingPathComponent("AppIcon-1024.png"))
    let menuBar36 = renderMenuBarIcon(pixelSize: 36)
    try writePNG(menuBar36, to: previewDir.appendingPathComponent("MenuBarIcon-36.png"))
    try writePNG(scaled(menuBar36, to: 144), to: previewDir.appendingPathComponent("MenuBarIcon-36@4x.png"))
    let icon128 = iconImage(128)
    try writePNG(icon128, to: previewDir.appendingPathComponent("AppIcon-128.png"))

    // Swatch preview of the 36px template icon enlarged 3x on light, blue, and dark menu bars.
    let panelWidth = 150, panelHeight = 150, panelCount = 3
    let previewContext = CGContext(
        data: nil,
        width: panelWidth * panelCount,
        height: panelHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: bitmapInfo
    )!
    previewContext.interpolationQuality = .none
    let panels: [(CGColor, CGColor)] = [
        (color(0.94, 0.94, 0.96), color(0, 0, 0, 1)),
        (color(0.05, 0.34, 0.78), color(1, 1, 1, 1)),
        (color(0.11, 0.11, 0.12), color(1, 1, 1, 1)),
    ]
    let magnified = 108
    for (index, panel) in panels.enumerated() {
        let originX = CGFloat(index * panelWidth)
        previewContext.setFillColor(panel.0)
        previewContext.fill(CGRect(x: originX, y: 0, width: CGFloat(panelWidth), height: CGFloat(panelHeight)))
        let glyph = renderMenuBarIcon(pixelSize: 36, ink: panel.1)
        let glyphRect = CGRect(
            x: originX + CGFloat(panelWidth - magnified) / 2,
            y: CGFloat(panelHeight - magnified) / 2,
            width: CGFloat(magnified),
            height: CGFloat(magnified)
        )
        previewContext.draw(glyph, in: glyphRect)
    }
    try writePNG(previewContext.makeImage()!, to: previewDir.appendingPathComponent("MenuBarIcon-preview.png"))
}

print("Generated \(icnsURL.path) and MenuBarIcon.png/@2x/@3x in \(resourcesDir.path)")
