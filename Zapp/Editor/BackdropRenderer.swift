import Cocoa
import CoreGraphics
import CoreImage

enum BackdropRenderer {
    static let presets: [(name: String, start: String, mid: String, end: String)] = [
        ("Cosmic Indigo", "#6366F1", "#8B5CF6", "#EC4899"),
        ("Oceanic Teal", "#0EA5E9", "#06B6D4", "#10B981"),
        ("Sunset Ember", "#F97316", "#EF4444", "#DB2777"),
        ("Graphite Pro", "#334155", "#1E293B", "#0F172A"),
        ("Mint Frost", "#A7F3D0", "#6EE7B7", "#3B82F6")
    ]

    /// Fast 4-corner alpha probe so window captures that already include transparent shadow padding
    /// aren't re-clipped on top of their outer drop shadow.
    static func imageHasTransparentCorners(_ cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        let points = [(0, 0), (max(0, w - 1), 0), (0, max(0, h - 1)), (max(0, w - 1), max(0, h - 1))]
        var pixel = [UInt8](repeating: 255, count: 4)
        for (px, py) in points {
            guard let cropped = cgImage.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)),
                  let ctx = CGContext(
                    data: &pixel,
                    width: 1,
                    height: 1,
                    bitsPerComponent: 8,
                    bytesPerRow: 4,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { continue }
            ctx.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            if pixel[3] < 245 {
                return true
            }
        }
        return false
    }

    /// Applies rounded corners + transparent drop shadow when enabled
    /// and the image doesn't already carry transparent outer margins.
    static func roundedImageIfNeeded(_ cgImage: CGImage, cornerRadius: CGFloat, shadowRadius: CGFloat = 0) -> CGImage {
        let transparentOuter = imageHasTransparentCorners(cgImage)
        guard !transparentOuter, (cornerRadius > 0 || shadowRadius > 0) else { return cgImage }
        let w = cgImage.width
        let h = cgImage.height
        let pad = shadowRadius > 0 ? Int(ceil(shadowRadius * 1.45)) : 0
        let outW = w + pad * 2
        let outH = h + pad * 2
        guard w > 1, h > 1,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: outW * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return cgImage }
        let cardRect = CGRect(x: pad, y: pad, width: w, height: h)
        let r = min(max(0, cornerRadius), min(CGFloat(w), CGFloat(h)) / 2)
        let path = CGPath(roundedRect: cardRect, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        if shadowRadius > 0 {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -shadowRadius * 0.35),
                blur: shadowRadius,
                color: NSColor.black.withAlphaComponent(0.38).cgColor
            )
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(path)
        ctx.clip()
        ctx.draw(cgImage, in: cardRect)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        return ctx.makeImage() ?? cgImage
    }

    /// Renders the full document (virtual canvas + base image + annotations + optional Backdrop) into a crisp CGImage.
    static func compositeDocument(
        baseImage: CGImage,
        canvasSize: CGSize,
        imageOrigin: CGPoint,
        imageSize: CGSize,
        annotations: [ZappAnnotation],
        backdrop: BackdropConfig,
        cropRect: CGRect? = nil
    ) -> CGImage? {
        let targetRect = cropRect ?? CGRect(origin: .zero, size: canvasSize)
        let contentW = max(1, Int(ceil(targetRect.width)))
        let contentH = max(1, Int(ceil(targetRect.height)))

        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let contentCtx = CGContext(
                data: nil,
                width: contentW,
                height: contentH,
                bitsPerComponent: 8,
                bytesPerRow: contentW * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        // Flip context so Y=0 is top-left matching our editor model
        contentCtx.translateBy(x: -targetRect.origin.x, y: CGFloat(contentH) + targetRect.origin.y)
        contentCtx.scaleBy(x: 1, y: -1)

        // Draw base image unclipped inside contentCtx (unified outer corner clipping happens in outCtx)
        contentCtx.saveGState()
        contentCtx.translateBy(x: imageOrigin.x, y: imageOrigin.y + imageSize.height)
        contentCtx.scaleBy(x: 1, y: -1)
        contentCtx.draw(baseImage, in: CGRect(origin: .zero, size: imageSize))
        contentCtx.restoreGState()

        // Draw annotations sorted by zBucket (imageOverlay -> regular -> spotlight)
        let sorted = annotations.sorted { $0.zBucket < $1.zBucket }
        for ann in sorted {
            drawAnnotation(ann, in: contentCtx, baseImage: baseImage, imageOrigin: imageOrigin, canvasSize: canvasSize)
        }

        guard let contentCG = contentCtx.makeImage() else { return nil }
        guard cropRect == nil else { return contentCG }

        let transparentBase = imageHasTransparentCorners(baseImage)
        let needsOuterCard = backdrop.enabled || backdrop.showWindowChrome || (!transparentBase && (backdrop.cornerRadius > 0 || backdrop.shadowRadius > 0))
        guard needsOuterCard else { return contentCG }

        let chromeH: CGFloat = backdrop.showWindowChrome ? max(36, backdrop.windowChromeHeight) : 0
        let cardContentH = CGFloat(contentH) + chromeH
        let shadowPad = (!backdrop.enabled && backdrop.shadowRadius > 0 && (!transparentBase || backdrop.showWindowChrome))
            ? ceil(backdrop.shadowRadius * 1.45)
            : 0
        let pad = backdrop.enabled ? backdrop.padding : shadowPad
        var finalW = contentW + Int(pad * 2)
        var finalH = Int(ceil(cardContentH)) + Int(pad * 2)

        if backdrop.enabled, let ratio = backdrop.aspectRatio.numericRatio {
            let curRatio = CGFloat(finalW) / CGFloat(max(1, finalH))
            if curRatio < ratio {
                finalW = Int(ceil(CGFloat(finalH) * ratio))
            } else {
                finalH = Int(ceil(CGFloat(finalW) / ratio))
            }
        }

        guard let outCtx = CGContext(
            data: nil,
            width: finalW,
            height: finalH,
            bitsPerComponent: 8,
            bytesPerRow: finalW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return contentCG }

        if backdrop.enabled {
            let colors = [
                backdrop.gradientStart.cgColor,
                backdrop.gradientMid.cgColor,
                backdrop.gradientEnd.cgColor
            ] as CFArray
            let locations: [CGFloat] = [0.0, 0.5, 1.0]
            if let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: locations) {
                let rad = backdrop.gradientAngle * .pi / 180.0
                let dx = cos(rad) * CGFloat(finalW) * 0.6
                let dy = sin(rad) * CGFloat(finalH) * 0.6
                let center = CGPoint(x: CGFloat(finalW) / 2, y: CGFloat(finalH) / 2)
                outCtx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: center.x - dx, y: center.y - dy),
                    end: CGPoint(x: center.x + dx, y: center.y + dy),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
        }

        let cardX = floor((CGFloat(finalW) - CGFloat(contentW)) / 2)
        let cardY = floor((CGFloat(finalH) - cardContentH) / 2)
        let cardRect = CGRect(x: cardX, y: cardY, width: CGFloat(contentW), height: cardContentH)
        let maxR = min(cardRect.width, cardRect.height) / 2
        let cornerR = min(max(0, backdrop.cornerRadius), maxR)

        let cardPath = CGPath(
            roundedRect: cardRect,
            cornerWidth: cornerR,
            cornerHeight: cornerR,
            transform: nil
        )

        let useCardShadow = backdrop.shadowRadius > 0 && (!transparentBase || backdrop.enabled || backdrop.showWindowChrome)
        outCtx.saveGState()
        if useCardShadow {
            outCtx.setShadow(
                offset: CGSize(width: 0, height: -backdrop.shadowRadius * 0.35),
                blur: backdrop.shadowRadius,
                color: NSColor.black.withAlphaComponent(backdrop.shadowOpacity).cgColor
            )
        }
        outCtx.beginTransparencyLayer(auxiliaryInfo: nil)

        // Single unified outer clip rounds Chrome top corners & screenshot bottom corners cleanly (zero double top corners)
        outCtx.saveGState()
        outCtx.addPath(cardPath)
        outCtx.clip()

        let imgDrawRect = CGRect(x: cardX, y: cardY, width: CGFloat(contentW), height: CGFloat(contentH))
        outCtx.draw(contentCG, in: imgDrawRect)

        if backdrop.showWindowChrome {
            // Note: outCtx uses bottom-up origin, so the top bar sits at cardRect.maxY - chromeH
            let barRect = CGRect(x: cardX, y: cardRect.maxY - chromeH, width: CGFloat(contentW), height: chromeH)
            let barBG = backdrop.windowChromeDark
                ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0)
                : NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0)
            outCtx.setFillColor(barBG.cgColor)
            outCtx.fill(barRect)

            // Crisp hairline between chrome bar and screenshot
            outCtx.setFillColor(
                backdrop.windowChromeDark
                    ? NSColor.white.withAlphaComponent(0.10).cgColor
                    : NSColor.black.withAlphaComponent(0.08).cgColor
            )
            outCtx.fill(CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width, height: 1))

            let dotD = max(9, min(18, chromeH * 0.27))
            let dotGap = dotD * 1.55
            let leftPad = max(14, chromeH * 0.34)
            let dotY = barRect.midY - dotD / 2
            let dotColors: [NSColor] = [
                NSColor(srgbRed: 1.0, green: 0.37, blue: 0.34, alpha: 1.0),
                NSColor(srgbRed: 1.0, green: 0.74, blue: 0.18, alpha: 1.0),
                NSColor(srgbRed: 0.15, green: 0.79, blue: 0.25, alpha: 1.0)
            ]
            for (idx, c) in dotColors.enumerated() {
                outCtx.setFillColor(c.cgColor)
                outCtx.fillEllipse(in: CGRect(x: barRect.minX + leftPad + CGFloat(idx) * dotGap, y: dotY, width: dotD, height: dotD))
            }
            if !backdrop.windowChromeTitle.isEmpty {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                paragraph.lineBreakMode = .byTruncatingTail
                let titleFont = NSFont.systemFont(ofSize: max(11, chromeH * 0.30), weight: .semibold)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: titleFont,
                    .foregroundColor: backdrop.windowChromeDark ? NSColor.white.withAlphaComponent(0.88) : NSColor.black.withAlphaComponent(0.78),
                    .paragraphStyle: paragraph
                ]
                let str = backdrop.windowChromeTitle as NSString
                let sz = str.size(withAttributes: attrs)
                let textClearX = leftPad + dotGap * 3 + 12
                let availW = max(20, barRect.width - textClearX * 2)
                let drawRect = CGRect(x: barRect.minX + textClearX, y: barRect.midY - sz.height / 2, width: availW, height: sz.height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: outCtx, flipped: false)
                str.draw(in: drawRect, withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        outCtx.restoreGState()
        outCtx.endTransparencyLayer()
        outCtx.restoreGState()
        return outCtx.makeImage() ?? contentCG
    }

    /// Shared annotation renderer used both by `CanvasView` (live flipped NSView CGContext) and `BackdropRenderer` export.
    static func drawAnnotation(
        _ ann: ZappAnnotation,
        in ctx: CGContext,
        baseImage: CGImage?,
        imageOrigin: CGPoint,
        canvasSize: CGSize
    ) {
        ctx.saveGState()
        ctx.setAlpha(ann.opacity)

        switch ann.kind {
        case .imageOverlay:
            if let data = ann.overlayImageData,
               let cg = ExportManager.decodeCGImage(fromData: data) {
                ctx.saveGState()
                // Flip inside rect because ctx is flipped (Y down)
                ctx.translateBy(x: ann.rect.minX, y: ann.rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(cg, in: CGRect(origin: .zero, size: ann.rect.size))
                ctx.restoreGState()
            }

        case .rectangle:
            let path = ann.isRough
                ? roughRectPath(ann.rect, seed: ann.roughSeed)
                : CGPath(roundedRect: ann.rect, cornerWidth: ann.cornerRadius, cornerHeight: ann.cornerRadius, transform: nil)
            if ann.fillColor.a > 0.01 {
                ctx.setFillColor(ann.fillColor.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }
            if ann.strokeWidth > 0 {
                ctx.setStrokeColor(ann.strokeColor.cgColor)
                ctx.setLineWidth(ann.strokeWidth)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
            }

        case .oval:
            let path = ann.isRough
                ? roughOvalPath(ann.rect, seed: ann.roughSeed)
                : CGPath(ellipseIn: ann.rect, transform: nil)
            if ann.fillColor.a > 0.01 {
                ctx.setFillColor(ann.fillColor.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }
            if ann.strokeWidth > 0 {
                ctx.setStrokeColor(ann.strokeColor.cgColor)
                ctx.setLineWidth(ann.strokeWidth)
                ctx.addPath(path)
                ctx.strokePath()
            }

        case .arrow:
            drawArrow(ann, in: ctx)

        case .pen:
            drawFreehand(ann, in: ctx)

        case .highlighter:
            drawHighlighter(ann, in: ctx)

        case .stepCounter:
            drawStepCounter(ann, in: ctx)

        case .text:
            drawTextLabel(ann, in: ctx)

        case .callout:
            drawCalloutBubble(ann, in: ctx)

        case .keycap:
            drawKeycapBadge(ann, in: ctx)

        case .magnifier:
            drawMagnifier(ann, in: ctx, baseImage: baseImage, imageOrigin: imageOrigin)

        case .pixelate, .blur:
            if let baseImage {
                let imgBounds = CGRect(origin: .zero, size: CGSize(width: baseImage.width, height: baseImage.height))
                let localRect = ann.rect.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y).intersection(imgBounds)
                if localRect.width >= 2, localRect.height >= 2,
                   let redacted = InpaintingEngine.renderRedactionRegion(
                    from: baseImage,
                    pixelRect: localRect,
                    isPixelate: ann.kind == .pixelate,
                    scale: ann.redactionScale
                   ) {
                    let drawRect = localRect.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
                    ctx.saveGState()
                    ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(redacted, in: CGRect(origin: .zero, size: drawRect.size))
                    ctx.restoreGState()
                }
            }

        case .textBlur:
            if let baseImage {
                let boxes = ann.textRedactSubRects.isEmpty ? [ann.rect] : ann.textRedactSubRects
                for box in boxes {
                    if ann.textRedactMode == .erase {
                        if let erased = InpaintingEngine.removeObject(
                            in: baseImage,
                            pixelRect: box.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)
                        ), let patch = erased.cropping(to: box.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)) {
                            ctx.saveGState()
                            ctx.translateBy(x: box.minX, y: box.maxY)
                            ctx.scaleBy(x: 1, y: -1)
                            ctx.draw(patch, in: CGRect(origin: .zero, size: box.size))
                            ctx.restoreGState()
                        }
                    } else if let redacted = InpaintingEngine.renderRedactionRegion(
                        from: baseImage,
                        pixelRect: box.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y),
                        isPixelate: false,
                        scale: max(10, ann.redactionScale)
                    ) {
                        ctx.saveGState()
                        ctx.translateBy(x: box.minX, y: box.maxY)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.draw(redacted, in: CGRect(origin: .zero, size: box.size))
                        ctx.restoreGState()
                    }
                }
            }

        case .spotlight:
            let dimAlpha = CGFloat(max(1, min(9, ann.spotlightDimLevel))) * 0.1
            ctx.setFillColor(NSColor.black.withAlphaComponent(dimAlpha).cgColor)
            let full = CGMutablePath()
            full.addRect(CGRect(origin: .zero, size: canvasSize))
            full.addRoundedRect(in: ann.rect, cornerWidth: ann.cornerRadius, cornerHeight: ann.cornerRadius)
            ctx.addPath(full)
            ctx.fillPath(using: .evenOdd)

        case .rulerImprint:
            drawRulerImprint(ann, in: ctx)

        case .guideImprint:
            ctx.setStrokeColor(ann.strokeColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            if ann.isVerticalGuide {
                ctx.move(to: CGPoint(x: ann.startPoint.x, y: 0))
                ctx.addLine(to: CGPoint(x: ann.startPoint.x, y: canvasSize.height))
            } else {
                ctx.move(to: CGPoint(x: 0, y: ann.startPoint.y))
                ctx.addLine(to: CGPoint(x: canvasSize.width, y: ann.startPoint.y))
            }
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    // MARK: - Sub-renderers

    private static func drawArrow(_ ann: ZappAnnotation, in ctx: CGContext) {
        let p0 = ann.startPoint
        let p1 = ann.endPoint
        let effectiveWidth = max(2.5, ann.strokeWidth)
        let headLen = max(18.0, effectiveWidth * 3.3)

        ctx.setStrokeColor(ann.strokeColor.cgColor)
        ctx.setFillColor(ann.strokeColor.cgColor)
        ctx.setLineWidth(effectiveWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let tangentAtEnd: CGPoint
        let tangentAtStart: CGPoint

        func unit(_ v: CGPoint) -> CGPoint {
            let l = max(0.001, hypot(v.x, v.y))
            return CGPoint(x: v.x / l, y: v.y / l)
        }

        if ann.arrowStyle == .curved, let ctrl = ann.controlPoint {
            tangentAtEnd = CGPoint(x: p1.x - ctrl.x, y: p1.y - ctrl.y)
            tangentAtStart = CGPoint(x: p0.x - ctrl.x, y: p0.y - ctrl.y)
            let uEnd = unit(tangentAtEnd)
            let uStart = unit(tangentAtStart)
            let drawEnd = hypot(tangentAtEnd.x, tangentAtEnd.y) > headLen ? CGPoint(x: p1.x - uEnd.x * headLen * 0.65, y: p1.y - uEnd.y * headLen * 0.65) : p1
            let drawStart = (ann.isDoubleHeaded && hypot(tangentAtStart.x, tangentAtStart.y) > headLen) ? CGPoint(x: p0.x - uStart.x * headLen * 0.65, y: p0.y - uStart.y * headLen * 0.65) : p0
            ctx.move(to: drawStart)
            ctx.addQuadCurve(to: drawEnd, control: ctrl)
            ctx.strokePath()
        } else if ann.arrowStyle == .elbow {
            let mid = ann.controlPoint ?? CGPoint(x: p1.x, y: p0.y)
            tangentAtEnd = CGPoint(x: p1.x - mid.x, y: p1.y - mid.y)
            tangentAtStart = CGPoint(x: p0.x - mid.x, y: p0.y - mid.y)
            let uEnd = unit(tangentAtEnd)
            let uStart = unit(tangentAtStart)
            let drawEnd = hypot(tangentAtEnd.x, tangentAtEnd.y) > headLen ? CGPoint(x: p1.x - uEnd.x * headLen * 0.65, y: p1.y - uEnd.y * headLen * 0.65) : p1
            let drawStart = (ann.isDoubleHeaded && hypot(tangentAtStart.x, tangentAtStart.y) > headLen) ? CGPoint(x: p0.x - uStart.x * headLen * 0.65, y: p0.y - uStart.y * headLen * 0.65) : p0
            ctx.move(to: drawStart)
            ctx.addLine(to: mid)
            ctx.addLine(to: drawEnd)
            ctx.strokePath()
        } else {
            let totalLen = hypot(p1.x - p0.x, p1.y - p0.y)
            tangentAtEnd = CGPoint(x: p1.x - p0.x, y: p1.y - p0.y)
            tangentAtStart = CGPoint(x: p0.x - p1.x, y: p0.y - p1.y)
            let uEnd = unit(tangentAtEnd)
            let insetEnd = totalLen > headLen * 1.4 ? headLen * 0.65 : 0
            let insetStart = (ann.isDoubleHeaded && totalLen > headLen * 2.1) ? headLen * 0.65 : 0
            let drawStart = CGPoint(x: p0.x + uEnd.x * insetStart, y: p0.y + uEnd.y * insetStart)
            let drawEnd = CGPoint(x: p1.x - uEnd.x * insetEnd, y: p1.y - uEnd.y * insetEnd)
            if ann.isRough {
                let mid = CGPoint(
                    x: (drawStart.x + drawEnd.x) / 2 + roughJitter(seed: ann.roughSeed, index: 1, amp: 2.5),
                    y: (drawStart.y + drawEnd.y) / 2 + roughJitter(seed: ann.roughSeed, index: 2, amp: 2.5)
                )
                ctx.move(to: drawStart)
                ctx.addQuadCurve(to: drawEnd, control: mid)
            } else {
                ctx.move(to: drawStart)
                ctx.addLine(to: drawEnd)
            }
            ctx.strokePath()
        }

        drawArrowHead(at: p1, direction: tangentAtEnd, width: effectiveWidth, in: ctx)
        if ann.isDoubleHeaded {
            drawArrowHead(at: p0, direction: tangentAtStart, width: effectiveWidth, in: ctx)
        }
    }

    private static func drawArrowHead(at tip: CGPoint, direction: CGPoint, width: CGFloat, in ctx: CGContext) {
        let len = max(0.001, hypot(direction.x, direction.y))
        let ux = direction.x / len
        let uy = direction.y / len
        let headLen = max(18.0, width * 3.3)
        let headHalfW = headLen * 0.45

        let base = CGPoint(x: tip.x - ux * headLen, y: tip.y - uy * headLen)
        let left = CGPoint(x: base.x - uy * headHalfW, y: base.y + ux * headHalfW)
        let right = CGPoint(x: base.x + uy * headHalfW, y: base.y - ux * headHalfW)

        ctx.move(to: tip)
        ctx.addLine(to: left)
        ctx.addLine(to: right)
        ctx.closePath()
        ctx.fillPath()
    }

    private static func drawFreehand(_ ann: ZappAnnotation, in ctx: CGContext) {
        let pts = smoothPoints(ann.points, passes: ann.penSmoothness)
        guard let first = pts.first else { return }
        ctx.setFillColor(ann.strokeColor.cgColor)
        ctx.setStrokeColor(ann.strokeColor.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if pts.count == 1 {
            let r = ann.strokeWidth * 0.65
            ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
            return
        }

        if ann.penVariableWidth {
            for i in 1..<pts.count {
                let a = pts[i - 1]
                let b = pts[i]
                let d = hypot(b.x - a.x, b.y - a.y)
                let factor = max(0.45, min(1.35, 1.25 - d * 0.018))
                ctx.setLineWidth(ann.strokeWidth * factor)
                ctx.move(to: a)
                ctx.addLine(to: b)
                ctx.strokePath()
            }
        } else {
            ctx.setLineWidth(ann.strokeWidth)
            ctx.move(to: first)
            for i in 1..<pts.count {
                ctx.addLine(to: pts[i])
            }
            ctx.strokePath()
        }
    }

    private static func drawHighlighter(_ ann: ZappAnnotation, in ctx: CGContext) {
        guard let first = ann.points.first else { return }
        ctx.setStrokeColor(ann.strokeColor.nsColor.withAlphaComponent(0.36).cgColor)
        ctx.setLineWidth(max(22, ann.strokeWidth * 3.6))
        ctx.setLineCap(ann.highlighterCap == .round ? .round : .square)
        ctx.setLineJoin(.round)
        ctx.move(to: first)
        for p in ann.points.dropFirst() {
            ctx.addLine(to: p)
        }
        if ann.points.count == 1 {
            ctx.addLine(to: CGPoint(x: first.x + 1, y: first.y))
        }
        ctx.strokePath()
    }

    private static func drawStepCounter(_ ann: ZappAnnotation, in ctx: CGContext) {
        let r = ann.rect
        ctx.setFillColor(ann.strokeColor.cgColor)
        ctx.fillEllipse(in: r)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: r)

        let str = "\(ann.stepNumber)" as NSString
        let font = NSFont.systemFont(ofSize: max(12, r.height * 0.54), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let size = str.size(withAttributes: attrs)
        let pt = CGPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        str.draw(at: pt, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawTextLabel(_ ann: ZappAnnotation, in ctx: CGContext) {
        let r = ann.rect
        let hasPill = ann.fillColor.a > 0.01

        // Draw pointer tail anchored cleanly on the border edge closest to target
        var tailInfo: (tip: CGPoint, b1: CGPoint, b2: CGPoint)?
        if ann.hasPointerTail {
            let target = ann.tailTarget ?? CGPoint(x: r.midX - 24, y: r.maxY + 28)
            let dx = target.x - r.midX
            let dy = target.y - r.midY
            let halfBase: CGFloat = 10
            let b1: CGPoint
            let b2: CGPoint
            if abs(dy) * max(1, r.width) >= abs(dx) * max(1, r.height) {
                let baseY = target.y >= r.midY ? r.maxY - 1 : r.minY + 1
                let bx = max(r.minX + 16, min(r.maxX - 16, target.x))
                b1 = CGPoint(x: bx - halfBase, y: baseY)
                b2 = CGPoint(x: bx + halfBase, y: baseY)
            } else {
                let baseX = target.x >= r.midX ? r.maxX - 1 : r.minX + 1
                let by = max(r.minY + 14, min(r.maxY - 14, target.y))
                b1 = CGPoint(x: baseX, y: by - halfBase)
                b2 = CGPoint(x: baseX, y: by + halfBase)
            }
            tailInfo = (target, b1, b2)
        }

        if hasPill {
            let bgPath = CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.setFillColor(ann.fillColor.cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
            ctx.setStrokeColor(ann.strokeColor.nsColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.5)
            ctx.addPath(bgPath)
            ctx.strokePath()
        }

        if let tail = tailInfo {
            let tailColor: CGColor = hasPill ? ann.fillColor.cgColor : ann.strokeColor.cgColor
            let tailPath = CGMutablePath()
            tailPath.move(to: tail.tip)
            tailPath.addLine(to: tail.b1)
            tailPath.addLine(to: tail.b2)
            tailPath.closeSubpath()
            ctx.setFillColor(tailColor)
            ctx.addPath(tailPath)
            ctx.fillPath()
            if hasPill {
                ctx.setStrokeColor(ann.strokeColor.nsColor.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(1.5)
                ctx.setLineJoin(.round)
                ctx.move(to: tail.b1)
                ctx.addLine(to: tail.tip)
                ctx.addLine(to: tail.b2)
                ctx.strokePath()
            }
        }

        let fontName = ann.isRough ? "Bradley Hand" : NSFont.systemFont(ofSize: ann.fontSize, weight: .semibold).fontName
        let font = NSFont(name: fontName, size: ann.fontSize) ?? NSFont.systemFont(ofSize: ann.fontSize, weight: .semibold)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: ann.strokeColor.nsColor
        ]
        if !hasPill {
            let shadow = NSShadow()
            shadow.shadowOffset = CGSize(width: 0, height: -1.5)
            shadow.shadowBlurRadius = 4
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
            attrs[.shadow] = shadow
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (ann.text as NSString).draw(in: r.insetBy(dx: 8, dy: 4), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawMagnifier(_ ann: ZappAnnotation, in ctx: CGContext, baseImage: CGImage?, imageOrigin: CGPoint) {
        let r = ann.rect
        guard r.width >= 4, r.height >= 4 else { return }

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -4),
            blur: 14,
            color: NSColor.black.withAlphaComponent(0.45).cgColor
        )
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        ctx.saveGState()
        ctx.addEllipse(in: r)
        ctx.clip()

        // Clean neutral glass backing so dragging near an edge never leaves a harsh black void
        ctx.setFillColor(NSColor(srgbRed: 0.13, green: 0.14, blue: 0.18, alpha: 1.0).cgColor)
        ctx.fill(r)

        if let baseImage {
            let zoom = max(1.2, ann.magnification)
            let srcW = r.width / zoom
            let srcH = r.height / zoom
            let centerInImg = CGPoint(x: r.midX - imageOrigin.x, y: r.midY - imageOrigin.y)
            let requestedSrc = CGRect(
                x: centerInImg.x - srcW / 2,
                y: centerInImg.y - srcH / 2,
                width: srcW,
                height: srcH
            )
            let imgBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
            let clipped = requestedSrc.intersection(imgBounds)
            if !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
               let cropped = baseImage.cropping(to: clipped) {
                let destRect = CGRect(
                    x: r.minX + (clipped.minX - requestedSrc.minX) * zoom,
                    y: r.minY + (clipped.minY - requestedSrc.minY) * zoom,
                    width: clipped.width * zoom,
                    height: clipped.height * zoom
                )
                ctx.saveGState()
                ctx.translateBy(x: destRect.minX, y: destRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .none
                ctx.draw(cropped, in: CGRect(origin: .zero, size: destRect.size))
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()

        ctx.endTransparencyLayer()
        ctx.restoreGState()

        // Crisp subtle inner highlight + outer lens ring
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: r.insetBy(dx: 1.5, dy: 1.5))

        ctx.setStrokeColor(ann.strokeColor.cgColor)
        ctx.setLineWidth(max(3.5, ann.strokeWidth * 0.55))
        ctx.strokeEllipse(in: r)
        ctx.restoreGState()
    }

    private static func drawRulerImprint(_ ann: ZappAnnotation, in ctx: CGContext) {
        let p0 = ann.startPoint
        let p1 = ann.endPoint
        let dist = Int(round(hypot(p1.x - p0.x, p1.y - p0.y)))
        ctx.setStrokeColor(ann.strokeColor.cgColor)
        ctx.setLineWidth(2.5)
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.strokePath()

        // End ticks
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        let len = max(1, hypot(dx, dy))
        let nx = -dy / len * 6
        let ny = dx / len * 6
        ctx.move(to: CGPoint(x: p0.x - nx, y: p0.y - ny))
        ctx.addLine(to: CGPoint(x: p0.x + nx, y: p0.y + ny))
        ctx.move(to: CGPoint(x: p1.x - nx, y: p1.y - ny))
        ctx.addLine(to: CGPoint(x: p1.x + nx, y: p1.y + ny))
        ctx.strokePath()

        let badge = "\(dist)px" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let sz = badge.size(withAttributes: attrs)
        let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
        let pill = CGRect(x: mid.x - sz.width / 2 - 7, y: mid.y - sz.height / 2 - 3, width: sz.width + 14, height: sz.height + 6)
        ctx.setFillColor(ann.strokeColor.cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        badge.draw(at: CGPoint(x: pill.minX + 7, y: pill.minY + 3), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawCalloutBubble(_ ann: ZappAnnotation, in ctx: CGContext) {
        let r = ann.rect.width > 20 ? ann.rect : CGRect(x: ann.rect.minX, y: ann.rect.minY, width: 280, height: 86)
        let bg = ann.fillColor.a > 0.08 ? ann.fillColor.nsColor : NSColor(srgbRed: 0.12, green: 0.13, blue: 0.17, alpha: 0.94)
        let border = ann.strokeColor.nsColor

        let tailTip = ann.tailTarget ?? CGPoint(x: r.minX + 36, y: r.maxY + 32)
        let clampedBaseX = max(r.minX + 20, min(r.maxX - 20, tailTip.x))
        let baseY = tailTip.y >= r.midY ? r.maxY : r.minY

        ctx.setFillColor(bg.cgColor)
        ctx.setStrokeColor(border.cgColor)
        ctx.setLineWidth(max(2.5, min(6.0, ann.strokeWidth * 0.5)))

        let bubblePath = CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(bubblePath)
        ctx.fillPath()
        ctx.addPath(bubblePath)
        ctx.strokePath()

        let tail = CGMutablePath()
        tail.move(to: tailTip)
        tail.addLine(to: CGPoint(x: clampedBaseX - 11, y: baseY))
        tail.addLine(to: CGPoint(x: clampedBaseX + 11, y: baseY))
        tail.closeSubpath()
        ctx.addPath(tail)
        ctx.fillPath()
        ctx.move(to: CGPoint(x: clampedBaseX - 11, y: baseY))
        ctx.addLine(to: tailTip)
        ctx.addLine(to: CGPoint(x: clampedBaseX + 11, y: baseY))
        ctx.strokePath()

        let font = NSFont.systemFont(ofSize: max(18, ann.fontSize * 0.9), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let txt = ann.text.isEmpty ? "Note" : ann.text
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (txt as NSString).draw(in: r.insetBy(dx: 16, dy: 12), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawKeycapBadge(_ ann: ZappAnnotation, in ctx: CGContext) {
        let label = ann.text.isEmpty ? "⌘⇧C" : ann.text
        let font = NSFont.monospacedSystemFont(ofSize: max(14, ann.fontSize * 0.9), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]
        let sz = (label as NSString).size(withAttributes: attrs)
        let w = max(ann.rect.width, sz.width + 24)
        let h = max(ann.rect.height, sz.height + 14)
        let r = CGRect(x: ann.rect.minX, y: ann.rect.minY, width: w, height: h)

        let outer = CGPath(roundedRect: r, cornerWidth: 9, cornerHeight: 9, transform: nil)
        ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 0.96).cgColor)
        ctx.addPath(outer)
        ctx.fillPath()

        let innerRect = r.insetBy(dx: 2, dy: 2)
        let inner = CGPath(roundedRect: CGRect(x: innerRect.minX, y: innerRect.minY, width: innerRect.width, height: max(8, innerRect.height - 3)), cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.setFillColor(NSColor(srgbRed: 0.22, green: 0.24, blue: 0.29, alpha: 1.0).cgColor)
        ctx.addPath(inner)
        ctx.fillPath()

        ctx.setStrokeColor(ann.strokeColor.nsColor.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(outer)
        ctx.strokePath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (label as NSString).draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2 - 1), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Power Image Operations (Colorblind Sim, Trim, Slice Cutout, Combine)

    static func applyColorVisionSimulation(_ cgImage: CGImage, mode: ColorVisionMode) -> CGImage {
        guard mode != .normal else { return cgImage }
        let ciInput = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIColorMatrix") else { return cgImage }
        filter.setValue(ciInput, forKey: kCIInputImageKey)

        switch mode {
        case .normal:
            return cgImage
        case .deuteranopia:
            filter.setValue(CIVector(x: 0.625, y: 0.375, z: 0, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0.70, y: 0.30, z: 0, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0, y: 0.30, z: 0.70, w: 0), forKey: "inputBVector")
        case .protanopia:
            filter.setValue(CIVector(x: 0.567, y: 0.433, z: 0, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0.558, y: 0.442, z: 0, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0, y: 0.242, z: 0.758, w: 0), forKey: "inputBVector")
        case .tritanopia:
            filter.setValue(CIVector(x: 0.95, y: 0.05, z: 0, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0, y: 0.433, z: 0.567, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0, y: 0.475, z: 0.525, w: 0), forKey: "inputBVector")
        case .grayscale:
            filter.setValue(CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0), forKey: "inputBVector")
        }

        guard let out = filter.outputImage else { return cgImage }
        let ciCtx = CIContext()
        return ciCtx.createCGImage(out, from: ciInput.extent) ?? cgImage
    }

    static func autoTrimWhitespace(in cgImage: CGImage, tolerance: Int = 10) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 12, h > 12 else { return nil }
        let bpr = w * 4
        var raw = [UInt8](repeating: 0, count: h * bpr)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let bgR = Int(raw[0]), bgG = Int(raw[1]), bgB = Int(raw[2]), bgA = Int(raw[3])
        func isBg(_ x: Int, _ y: Int) -> Bool {
            let idx = y * bpr + x * 4
            return abs(Int(raw[idx]) - bgR) <= tolerance &&
                   abs(Int(raw[idx + 1]) - bgG) <= tolerance &&
                   abs(Int(raw[idx + 2]) - bgB) <= tolerance &&
                   abs(Int(raw[idx + 3]) - bgA) <= tolerance
        }

        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            for x in 0..<w where !isBg(x, y) {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        let crop = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        if Int(crop.width) >= w - 2 && Int(crop.height) >= h - 2 { return nil }
        return cgImage.cropping(to: crop)
    }

    /// Cuts out ONLY the exact selected rectangular area cleanly to transparent while keeping surrounding pixels untouched.
    static func cutArea(in cgImage: CGImage, rect: CGRect) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        let imgBounds = CGRect(x: 0, y: 0, width: w, height: h)
        let clamped = rect.standardized.intersection(imgBounds)
        guard clamped.width >= 2, clamped.height >= 2,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(imgBounds)
        ctx.draw(cgImage, in: imgBounds)
        let clearMinX = floor(clamped.minX)
        let clearMaxX = ceil(clamped.maxX)
        let clearTopY = floor(clamped.minY)
        let clearBotY = ceil(clamped.maxY)
        let cgClearRect = CGRect(
            x: clearMinX,
            y: CGFloat(h) - clearBotY,
            width: max(1, clearMaxX - clearMinX),
            height: max(1, clearBotY - clearTopY)
        )
        ctx.clear(cgClearRect)
        return ctx.makeImage()
    }

    /// Slices out a middle or edge horizontal/vertical band and joins remaining halves either seamlessly (0px)
    /// or with a clean translucent zig-zag tear seam that preserves rounded/transparent window edges.
    static func sliceCutout(
        in cgImage: CGImage,
        stripRect: CGRect,
        isHorizontalStrip: Bool,
        seamlessJoin: Bool = false
    ) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        if isHorizontalStrip {
            let cutTop = max(0, min(h - 6, Int(round(stripRect.minY))))
            let cutBot = max(cutTop + 4, min(h, Int(round(stripRect.maxY))))
            let topH = cutTop
            let botH = h - cutBot
            let showSeam = !seamlessJoin && topH > 0 && botH > 0
            let seamH = showSeam ? 14 : 0
            let outH = topH + seamH + botH
            guard outH >= 8,
                  let ctx = CGContext(data: nil, width: w, height: outH, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

            ctx.clear(CGRect(x: 0, y: 0, width: w, height: outH))

            if topH > 0, let topCrop = cgImage.cropping(to: CGRect(x: 0, y: 0, width: w, height: topH)) {
                ctx.draw(topCrop, in: CGRect(x: 0, y: botH + seamH, width: w, height: topH))
            }
            if botH > 0, let botCrop = cgImage.cropping(to: CGRect(x: 0, y: cutBot, width: w, height: botH)) {
                ctx.draw(botCrop, in: CGRect(x: 0, y: 0, width: w, height: botH))
            }

            if showSeam {
                // Draw subtle torn seam only across opaque content bounds so transparent margins stay clear
                let spanA = opaqueHorizontalSpan(in: cgImage, nearRow: max(0, cutTop - 1))
                let spanB = opaqueHorizontalSpan(in: cgImage, nearRow: min(h - 1, cutBot))
                let seamMinX = CGFloat(min(spanA.minX, spanB.minX))
                let seamMaxX = CGFloat(max(spanA.maxX, spanB.maxX))
                let midY = CGFloat(botH) + CGFloat(seamH) / 2
                let bandRect = CGRect(x: seamMinX, y: CGFloat(botH), width: max(1, seamMaxX - seamMinX), height: CGFloat(seamH))
                ctx.setFillColor(NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 0.85).cgColor)
                ctx.fill(bandRect)

                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.82).cgColor)
                ctx.setLineWidth(1.6)
                let step: CGFloat = 14
                var x = seamMinX
                ctx.move(to: CGPoint(x: seamMinX, y: midY - 3.5))
                var up = true
                while x < seamMaxX {
                    x += step
                    ctx.addLine(to: CGPoint(x: min(seamMaxX, x), y: up ? midY + 3.5 : midY - 3.5))
                    up.toggle()
                }
                ctx.strokePath()
            }
            return ctx.makeImage()
        } else {
            let cutLeft = max(0, min(w - 6, Int(round(stripRect.minX))))
            let cutRight = max(cutLeft + 4, min(w, Int(round(stripRect.maxX))))
            let leftW = cutLeft
            let rightW = w - cutRight
            let showSeam = !seamlessJoin && leftW > 0 && rightW > 0
            let seamW = showSeam ? 14 : 0
            let outW = leftW + seamW + rightW
            guard outW >= 8,
                  let ctx = CGContext(data: nil, width: outW, height: h, bitsPerComponent: 8, bytesPerRow: outW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

            ctx.clear(CGRect(x: 0, y: 0, width: outW, height: h))

            if leftW > 0, let leftCrop = cgImage.cropping(to: CGRect(x: 0, y: 0, width: leftW, height: h)) {
                ctx.draw(leftCrop, in: CGRect(x: 0, y: 0, width: leftW, height: h))
            }
            if rightW > 0, let rightCrop = cgImage.cropping(to: CGRect(x: cutRight, y: 0, width: rightW, height: h)) {
                ctx.draw(rightCrop, in: CGRect(x: leftW + seamW, y: 0, width: rightW, height: h))
            }

            if showSeam {
                let spanA = opaqueVerticalSpan(in: cgImage, nearCol: max(0, cutLeft - 1))
                let spanB = opaqueVerticalSpan(in: cgImage, nearCol: min(w - 1, cutRight))
                let seamMinY = CGFloat(h - max(spanA.maxY, spanB.maxY))
                let seamMaxY = CGFloat(h - min(spanA.minY, spanB.minY))
                let midX = CGFloat(leftW) + CGFloat(seamW) / 2
                let bandRect = CGRect(x: CGFloat(leftW), y: seamMinY, width: CGFloat(seamW), height: max(1, seamMaxY - seamMinY))
                ctx.setFillColor(NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 0.85).cgColor)
                ctx.fill(bandRect)

                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.82).cgColor)
                ctx.setLineWidth(1.6)
                let step: CGFloat = 14
                var y = seamMinY
                ctx.move(to: CGPoint(x: midX - 3.5, y: seamMinY))
                var right = true
                while y < seamMaxY {
                    y += step
                    ctx.addLine(to: CGPoint(x: right ? midX + 3.5 : midX - 3.5, y: min(seamMaxY, y)))
                    right.toggle()
                }
                ctx.strokePath()
            }
            return ctx.makeImage()
        }
    }

    private static func opaqueHorizontalSpan(in cgImage: CGImage, nearRow row: Int) -> (minX: Int, maxX: Int) {
        let w = cgImage.width
        guard w > 0, let buf = BitmapBuffer(cgImage: cgImage) else { return (0, w) }
        let y = max(0, min(cgImage.height - 1, row))
        var minX = 0
        var maxX = w
        while minX < w - 1 && buf.pixel(x: minX, y: y).a < 32 { minX += 1 }
        while maxX > minX + 1 && buf.pixel(x: maxX - 1, y: y).a < 32 { maxX -= 1 }
        return (maxX - minX > 16) ? (minX, maxX) : (0, w)
    }

    private static func opaqueVerticalSpan(in cgImage: CGImage, nearCol col: Int) -> (minY: Int, maxY: Int) {
        let h = cgImage.height
        guard h > 0, let buf = BitmapBuffer(cgImage: cgImage) else { return (0, h) }
        let x = max(0, min(cgImage.width - 1, col))
        var minY = 0
        var maxY = h
        while minY < h - 1 && buf.pixel(x: x, y: minY).a < 32 { minY += 1 }
        while maxY > minY + 1 && buf.pixel(x: x, y: maxY - 1).a < 32 { maxY -= 1 }
        return (maxY - minY > 16) ? (minY, maxY) : (0, h)
    }

    static func combineImages(
        _ images: [CGImage],
        sideBySide: Bool = true,
        addBeforeAfterLabels: Bool = true,
        spacing: CGFloat = 24
    ) -> CGImage? {
        guard !images.isEmpty else { return nil }
        if images.count == 1 { return images[0] }
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        let pad: CGFloat = 28
        let totalW: Int
        let totalH: Int

        if sideBySide {
            let maxH = images.map(\.height).max() ?? 100
            let sumW = images.reduce(0) { $0 + $1.width }
            totalW = Int(pad * 2 + CGFloat(sumW) + spacing * CGFloat(images.count - 1))
            totalH = Int(pad * 2 + CGFloat(maxH))
        } else {
            let maxW = images.map(\.width).max() ?? 100
            let sumH = images.reduce(0) { $0 + $1.height }
            totalW = Int(pad * 2 + CGFloat(maxW))
            totalH = Int(pad * 2 + CGFloat(sumH) + spacing * CGFloat(images.count - 1))
        }

        guard let ctx = CGContext(data: nil, width: totalW, height: totalH, bitsPerComponent: 8, bytesPerRow: totalW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        var cursorX = pad
        var cursorY = CGFloat(totalH) - pad

        for (idx, cg) in images.enumerated() {
            let w = CGFloat(cg.width)
            let h = CGFloat(cg.height)
            let drawRect: CGRect
            if sideBySide {
                let y = (CGFloat(totalH) - h) / 2
                drawRect = CGRect(x: cursorX, y: y, width: w, height: h)
                cursorX += w + spacing
            } else {
                let x = (CGFloat(totalW) - w) / 2
                cursorY -= h
                drawRect = CGRect(x: x, y: cursorY, width: w, height: h)
                cursorY -= spacing
            }

            let path = CGPath(roundedRect: drawRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.draw(cg, in: drawRect)
            ctx.restoreGState()

            if addBeforeAfterLabels && images.count == 2 {
                let title = (idx == 0 ? "BEFORE" : "AFTER") as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .bold),
                    .foregroundColor: NSColor.white
                ]
                let sz = title.size(withAttributes: attrs)
                let pill = CGRect(x: drawRect.minX + 12, y: drawRect.maxY - sz.height - 18, width: sz.width + 16, height: sz.height + 8)
                ctx.setFillColor((idx == 0 ? NSColor.systemOrange : NSColor.systemGreen).withAlphaComponent(0.92).cgColor)
                ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                title.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 4), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }

        return ctx.makeImage()
    }

    // MARK: - Rough Path & Smoothing Helpers

    private static func roughJitter(seed: UInt32, index: Int, amp: CGFloat) -> CGFloat {
        var x = seed ^ UInt32(index &* 2654435761)
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        let normalized = CGFloat(x % 1000) / 1000.0 - 0.5
        return normalized * amp * 2.0
    }

    private static func roughRectPath(_ r: CGRect, seed: UInt32) -> CGPath {
        let path = CGMutablePath()
        let corners = [
            CGPoint(x: r.minX, y: r.minY),
            CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.maxX, y: r.maxY),
            CGPoint(x: r.minX, y: r.maxY)
        ]
        for i in 0..<4 {
            let a = corners[i]
            let b = corners[(i + 1) % 4]
            let j1 = CGPoint(
                x: a.x + roughJitter(seed: seed, index: i * 4, amp: 2.0),
                y: a.y + roughJitter(seed: seed, index: i * 4 + 1, amp: 2.0)
            )
            let mid = CGPoint(
                x: (a.x + b.x) / 2 + roughJitter(seed: seed, index: i * 4 + 2, amp: 2.6),
                y: (a.y + b.y) / 2 + roughJitter(seed: seed, index: i * 4 + 3, amp: 2.6)
            )
            if i == 0 { path.move(to: j1) }
            path.addQuadCurve(to: b, control: mid)
        }
        path.closeSubpath()
        return path
    }

    private static func roughOvalPath(_ r: CGRect, seed: UInt32) -> CGPath {
        let path = CGMutablePath()
        let steps = 20
        let cx = r.midX
        let cy = r.midY
        let rx = r.width / 2
        let ry = r.height / 2
        for i in 0...steps {
            let theta = CGFloat(i) / CGFloat(steps) * .pi * 2.0
            let j = roughJitter(seed: seed, index: i, amp: 2.0)
            let pt = CGPoint(x: cx + cos(theta) * (rx + j), y: cy + sin(theta) * (ry - j))
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }

    private static func smoothPoints(_ points: [CGPoint], passes: Int) -> [CGPoint] {
        guard points.count > 2, passes > 0 else { return points }
        var current = points
        for _ in 0..<min(4, passes) {
            var next: [CGPoint] = [current[0]]
            for i in 1..<(current.count - 1) {
                let p0 = current[i - 1]
                let p1 = current[i]
                let p2 = current[i + 1]
                next.append(CGPoint(
                    x: (p0.x + p1.x * 2 + p2.x) / 4,
                    y: (p0.y + p1.y * 2 + p2.y) / 4
                ))
            }
            next.append(current[current.count - 1])
            current = next
        }
        return current
    }
}
