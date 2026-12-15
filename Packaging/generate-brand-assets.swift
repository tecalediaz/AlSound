import AppKit
import Foundation

// Geometry comes from the two paths in Brand/AlSound-neg_1.svg. The source
// SVGs remain in the repository so the original artwork is never lost.
let source = URL(fileURLWithPath: "Brand/AlSound-neg_1.svg")
let svg = try String(contentsOf: source, encoding: .utf8)
guard svg.contains("viewBox=\"0 0 552.84 469.99\"") && svg.components(separatedBy: "<path ").count == 3 else {
    fatalError("The AlSound isotipo changed. Update its rasterizer before building.")
}

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Brand/generated")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func point(_ x: CGFloat, _ y: CGFloat, scale: CGFloat, offsetX: CGFloat, offsetY: CGFloat) -> NSPoint {
    NSPoint(x: offsetX + x * scale, y: offsetY + (469.99 - y) * scale)
}

/// `lowerColor` pinta el lóbulo de abajo; en el ícono de la app es el azul de marca, como la pupila de AlOnDisplay.
func drawMark(in rect: NSRect, color: NSColor, lowerColor: NSColor? = nil) {
    let scale = min(rect.width / 552.84, rect.height / 469.99)
    let offsetX = rect.midX - 552.84 * scale / 2
    let offsetY = rect.midY - 469.99 * scale / 2
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        point(x, y, scale: scale, offsetX: offsetX, offsetY: offsetY)
    }
    let shape = NSBezierPath()
    shape.move(to: p(276.42, 235))
    shape.line(to: p(0, 235))
    shape.curve(to: p(138.21, 0), controlPoint1: p(5.94, 119.6), controlPoint2: p(65.55, 0))
    shape.curve(to: p(276.42, 235), controlPoint1: p(210.87, 0), controlPoint2: p(270.48, 119.6))
    shape.close()
    color.setFill()
    shape.fill()
    let lower = NSBezierPath()
    lower.move(to: p(276.42, 234.99))
    lower.line(to: p(552.84, 234.99))
    lower.curve(to: p(414.63, 469.99), controlPoint1: p(546.9, 350.39), controlPoint2: p(487.29, 469.99))
    lower.curve(to: p(276.42, 234.99), controlPoint1: p(341.97, 469.99), controlPoint2: p(282.36, 350.39))
    lower.close()
    (lowerColor ?? color).setFill()
    lower.fill()
}

func render(_ name: String, size: Int, iconBackground: Bool, markColor: NSColor) throws {
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else {
        fatalError("Could not create image bitmap")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()
    if iconBackground {
        // Igual que el ícono de AlOnDisplay: cuadrado azul noche de 824/1024 sobre una sombra suave,
        // con la marca blanca a la mitad del lado. Así las dos apps se ven de la misma familia.
        let side = CGFloat(size) * 824 / 1024
        let inset = (CGFloat(size) - side) / 2
        let tile = NSRect(x: inset, y: inset, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -side * 0.012)
        shadow.shadowBlurRadius = side * 0.03
        shadow.set()
        NSColor(srgbRed: 0.043, green: 0.071, blue: 0.125, alpha: 1).setFill()
        NSBezierPath(roundedRect: tile, xRadius: side * 0.225, yRadius: side * 0.225).fill()
        NSGraphicsContext.restoreGraphicsState()
        let markSide = side * 0.52
        drawMark(
            in: NSRect(
                x: (CGFloat(size) - markSide) / 2, y: (CGFloat(size) - markSide) / 2, width: markSide, height: markSide),
            color: markColor, lowerColor: NSColor(srgbRed: 0.302, green: 0.580, blue: 1.000, alpha: 1))
    } else {
        let side = CGFloat(size) * 0.92
        drawMark(
            in: NSRect(x: (CGFloat(size) - side) / 2, y: (CGFloat(size) - side) / 2, width: side, height: side),
            color: markColor)
    }
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Could not encode image")
    }
    try data.write(to: output.appendingPathComponent(name))
}

try render("mark-negative.png", size: 128, iconBackground: false, markColor: .black)
try render("mark-positive.png", size: 128, iconBackground: false, markColor: NSColor(calibratedWhite: 0.949, alpha: 1))
try render("AlSound-icon-1024.png", size: 1024, iconBackground: true, markColor: .white)
