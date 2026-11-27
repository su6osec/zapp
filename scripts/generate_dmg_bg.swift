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
        .foregroundColor: NSColor.white.withAlphaComponent(0.68)
    ]
    let sub = "Drag Zapp into your Applications folder" as NSString
    let subSz = sub.size(withAttributes: subAttrs)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    title.draw(at: CGPoint(x: (logicalW - titleSz.width) / 2, y: 34), withAttributes: titleAttrs)
    sub.draw(at: CGPoint(x: (logicalW - subSz.width) / 2, y: 64), withAttributes: subAttrs)
    NSGraphicsContext.restoreGraphicsState()

    // 4. Subtle frosted pedestals + crisp light label pills under both drop targets
    func drawPedestal(centerX: CGFloat, pillCenterX: CGFloat, labelPillWidth: CGFloat) {
        let width: CGFloat = 158
        let height: CGFloat = 166
        let rect = CGRect(x: centerX - width / 2, y: 140, width: width, height: height)
        let path = CGPath(roundedRect: rect, cornerWidth: 28, cornerHeight: 28, transform: nil)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(path)
        ctx.strokePath()

        // High-contrast capsule pill centered around Finder's black label text (canvas y ≈ 274...286)
        let pillH: CGFloat = 21
        let pillRect = CGRect(x: pillCenterX - labelPillWidth / 2, y: 269.0, width: labelPillWidth, height: pillH)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
        ctx.setFillColor(NSColor(srgbRed: 0.94, green: 0.95, blue: 0.98, alpha: 0.92).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
    }
    drawPedestal(centerX: 180, pillCenterX: 179.25, labelPillWidth: 56)
    drawPedestal(centerX: 460, pillCenterX: 459.0, labelPillWidth: 98)

    // 5. Sleek glowing arrow from Zapp -> Applications
    let arrowStart = CGPoint(x: 284, y: 210)
    let arrowEnd = CGPoint(x: 356, y: 210)
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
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
