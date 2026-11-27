#!/usr/bin/env swift
import Cocoa

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate_dmg_bg.swift <out_1x.png> <out_2x.png>\n", stderr)
    exit(1)
}

let out1xPath = CommandLine.arguments[1]
let out2xPath = CommandLine.arguments[2]

func renderBackground(scale: CGFloat) -> Data? {
    let logicalW: CGFloat = 640
    let logicalH: CGFloat = 400
    let pxW = Int(logicalW * scale)
    let pxH = Int(logicalH * scale)

    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    // Flip to top-left logical coordinate space matching Finder icon coordinates
    ctx.translateBy(x: 0, y: CGFloat(pxH))
    ctx.scaleBy(x: scale, y: -scale)

    // 1. Rich dark obsidian-to-indigo backdrop
    let bgColors = [
        NSColor(srgbRed: 0.08, green: 0.09, blue: 0.14, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.11, green: 0.12, blue: 0.20, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.07, green: 0.08, blue: 0.12, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: logicalW, y: logicalH),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    // 2. Soft ambient studio glows behind Zapp (left) and Applications (right)
    func drawGlow(center: CGPoint, radius: CGFloat, color: NSColor) {
        let colors = [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
    }
    drawGlow(center: CGPoint(x: 180, y: 205), radius: 155, color: NSColor(srgbRed: 0.98, green: 0.52, blue: 0.14, alpha: 0.15))
    drawGlow(center: CGPoint(x: 460, y: 205), radius: 155, color: NSColor(srgbRed: 0.35, green: 0.56, blue: 0.98, alpha: 0.15))

    // 3. Top Installer Heading
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 21, weight: .bold),
        .foregroundColor: NSColor.white
    ]
    let title = "Install Zapp" as NSString
    let titleSz = title.size(withAttributes: titleAttrs)

    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .regular),
        .foregroundColor: NSColor.white.withAlphaComponent(0.72)
    ]
    let sub = "Drag Zapp into your Applications folder" as NSString
    let subSz = sub.size(withAttributes: subAttrs)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    title.draw(at: CGPoint(x: (logicalW - titleSz.width) / 2, y: 28), withAttributes: titleAttrs)
    sub.draw(at: CGPoint(x: (logicalW - subSz.width) / 2, y: 58), withAttributes: subAttrs)
    NSGraphicsContext.restoreGraphicsState()

    // 4. Unified frosted drop tray (high contrast for Finder's black labels without per-icon borders or pills)
    let trayRect = CGRect(x: 72, y: 128, width: 496, height: 196)
    let trayPath = CGPath(roundedRect: trayRect, cornerWidth: 22, cornerHeight: 22, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.setFillColor(NSColor(srgbRed: 0.90, green: 0.92, blue: 0.96, alpha: 1.0).cgColor)
    ctx.addPath(trayPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(trayPath)
    ctx.clip()
    let trayColors = [
        NSColor(srgbRed: 0.93, green: 0.95, blue: 0.98, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.87, green: 0.90, blue: 0.95, alpha: 1.0).cgColor
    ] as CFArray
    if let trayGrad = CGGradient(colorsSpace: cs, colors: trayColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            trayGrad,
            start: CGPoint(x: trayRect.midX, y: trayRect.minY),
            end: CGPoint(x: trayRect.midX, y: trayRect.maxY),
            options: []
        )
    }
    drawGlow(center: CGPoint(x: 180, y: 210), radius: 130, color: NSColor(srgbRed: 0.98, green: 0.56, blue: 0.18, alpha: 0.12))
    drawGlow(center: CGPoint(x: 460, y: 210), radius: 130, color: NSColor(srgbRed: 0.24, green: 0.52, blue: 0.96, alpha: 0.12))
    ctx.restoreGState()

    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.65).cgColor)
    ctx.setLineWidth(1.0)
    ctx.addPath(trayPath)
    ctx.strokePath()

    // 5. Sleek directional arrow from Zapp -> Applications
    let arrowStart = CGPoint(x: 280, y: 210)
    let arrowEnd = CGPoint(x: 360, y: 210)
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(NSColor(srgbRed: 0.25, green: 0.29, blue: 0.38, alpha: 0.65).cgColor)
    ctx.setLineWidth(3.0)
    ctx.move(to: arrowStart)
    ctx.addLine(to: arrowEnd)
    ctx.strokePath()

    ctx.move(to: CGPoint(x: arrowEnd.x - 11, y: arrowEnd.y - 10))
    ctx.addLine(to: arrowEnd)
    ctx.addLine(to: CGPoint(x: arrowEnd.x - 11, y: arrowEnd.y + 10))
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Subtle bottom metadata caption
    let footAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.white.withAlphaComponent(0.45)
    ]
    let foot = "macOS 14.0+  •  Apple Silicon (arm64)  •  Free & Open Source" as NSString
    let footSz = foot.size(withAttributes: footAttrs)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    foot.draw(at: CGPoint(x: (logicalW - footSz.width) / 2, y: 356), withAttributes: footAttrs)
    NSGraphicsContext.restoreGraphicsState()

    guard let cg = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    rep.size = NSSize(width: logicalW, height: logicalH)
    return rep.representation(using: .png, properties: [:])
}

guard let d1 = renderBackground(scale: 1.0),
      let d2 = renderBackground(scale: 2.0) else {
    fputs("Failed to render DMG background\n", stderr)
    exit(1)
}

try d1.write(to: URL(fileURLWithPath: out1xPath), options: .atomic)
try d2.write(to: URL(fileURLWithPath: out2xPath), options: .atomic)
print("DMG_BG_RENDERED")
