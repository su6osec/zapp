import Cocoa
import CoreGraphics

struct PixelColorInfo {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    let a: UInt8

    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: CGFloat(a) / 255.0
        )
    }

    var hexWithHash: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    var hexWithoutHash: String {
        String(format: "%02X%02X%02X", r, g, b)
    }

    var rgbString: String {
        "rgb(\(r), \(g), \(b))"
    }

    var oklch: (l: Double, c: Double, h: Double) {
        ColorAndRulerMath.srgbToOKLCH(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0)
    }

    var oklchString: String {
        let v = oklch
        return String(format: "oklch(%.2f%% %.3f %.1f)", v.l * 100.0, v.c, v.h)
    }
}

struct ContrastReport {
    let wcagRatio: Double
    let apcaLc: Double
    let foreground: PixelColorInfo
    let background: PixelColorInfo

    var wcagLabel: String {
        let grade: String
        if wcagRatio >= 7.0 { grade = "AAA" }
        else if wcagRatio >= 4.5 { grade = "AA" }
        else if wcagRatio >= 3.0 { grade = "AA Large" }
        else { grade = "Fail" }
        return String(format: "WCAG %.2f:1 (%@)", wcagRatio, grade)
    }

    var apcaLabel: String {
        let absLc = abs(apcaLc)
        let tier: String
        if absLc >= 90 { tier = "Preferred" }
        else if absLc >= 75 { tier = "Body" }
        else if absLc >= 60 { tier = "Large" }
        else if absLc >= 45 { tier = "Headline" }
        else { tier = "Low" }
        return String(format: "APCA Lc %.0f (%@)", apcaLc, tier)
    }
}

struct RulerMeasurement {
    let origin: CGPoint
    let leftX: CGFloat
    let rightX: CGFloat
    let topY: CGFloat
    let bottomY: CGFloat

    var horizontalSpan: Int { max(0, Int(round(rightX - leftX))) }
    var verticalSpan: Int { max(0, Int(round(bottomY - topY))) }
    var boundingRect: CGRect {
        CGRect(x: leftX, y: topY, width: max(1, rightX - leftX), height: max(1, bottomY - topY))
    }
}

struct BitmapBuffer {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let data: [UInt8] // RGBA8888

    init?(cgImage: CGImage) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        let bpr = w * 4
        var buf = [UInt8](repeating: 0, count: h * bpr)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &buf,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bpr,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.width = w
        self.height = h
        self.bytesPerRow = bpr
        self.data = buf
    }

    /// Coordinates are in top-left origin pixel space (0..<width, 0..<height).
    func pixel(x: Int, y: Int) -> PixelColorInfo {
        let cx = max(0, min(width - 1, x))
        let cy = max(0, min(height - 1, y))
        let idx = cy * bytesPerRow + cx * 4
        return PixelColorInfo(r: data[idx], g: data[idx + 1], b: data[idx + 2], a: data[idx + 3])
    }

    func colorDistance(x1: Int, y1: Int, x2: Int, y2: Int) -> Double {
        let p1 = pixel(x: x1, y: y1)
        let p2 = pixel(x: x2, y: y2)
        let dr = Double(Int(p1.r) - Int(p2.r))
        let dg = Double(Int(p1.g) - Int(p2.g))
        let db = Double(Int(p1.b) - Int(p2.b))
        let da = Double(Int(p1.a) - Int(p2.a))
        return sqrt(dr * dr + dg * dg + db * db + da * da)
    }
}

enum ColorAndRulerMath {
    // MARK: - OKLCH Conversion

    static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    static func srgbToOKLCH(r: Double, g: Double, b: Double) -> (l: Double, c: Double, h: Double) {
        let lr = srgbToLinear(r)
        let lg = srgbToLinear(g)
        let lb = srgbToLinear(b)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let l_ = cbrt(l)
        let m_ = cbrt(m)
        let s_ = cbrt(s)

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let bLab = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

        let C = sqrt(a * a + bLab * bLab)
        var H = atan2(bLab, a) * 180.0 / .pi
        if H < 0 { H += 360.0 }
        return (L, C, C < 0.0001 ? 0.0 : H)
    }

    // MARK: - WCAG 2.0 & APCA Contrast

    static func wcagRelativeLuminance(_ p: PixelColorInfo) -> Double {
        let r = srgbToLinear(Double(p.r) / 255.0)
        let g = srgbToLinear(Double(p.g) / 255.0)
        let b = srgbToLinear(Double(p.b) / 255.0)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    static func wcagContrastRatio(_ c1: PixelColorInfo, _ c2: PixelColorInfo) -> Double {
        let l1 = wcagRelativeLuminance(c1)
        let l2 = wcagRelativeLuminance(c2)
        let hi = max(l1, l2)
        let lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    static func apcaContrastLc(foreground: PixelColorInfo, background: PixelColorInfo) -> Double {
        func yFromSRGB(_ p: PixelColorInfo) -> Double {
            let r = pow(Double(p.r) / 255.0, 2.4)
            let g = pow(Double(p.g) / 255.0, 2.4)
            let b = pow(Double(p.b) / 255.0, 2.4)
            var y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
            if y < 0.022 {
                y += pow(0.022 - y, 1.414)
            }
            return y
        }

        let yTxt = yFromSRGB(foreground)
        let yBg = yFromSRGB(background)
        if abs(yBg - yTxt) < 0.0005 { return 0 }

        if yBg > yTxt {
            let sapc = (pow(yBg, 0.56) - pow(yTxt, 0.57)) * 1.14
            return sapc < 0.1 ? 0 : (sapc - 0.027) * 100.0
        } else {
            let sapc = (pow(yBg, 0.65) - pow(yTxt, 0.62)) * 1.14
            return sapc > -0.1 ? 0 : (sapc + 0.027) * 100.0
        }
    }

    /// Estimates foreground vs background colors inside a region by picking the two dominant luminance extremes.
    static func analyzeContrast(in buffer: BitmapBuffer, pixelRect: CGRect) -> ContrastReport? {
        let x0 = max(0, Int(floor(pixelRect.minX)))
        let y0 = max(0, Int(floor(pixelRect.minY)))
        let x1 = min(buffer.width - 1, Int(ceil(pixelRect.maxX)))
        let y1 = min(buffer.height - 1, Int(ceil(pixelRect.maxY)))
        guard x1 > x0, y1 > y0 else { return nil }

        let stepX = max(1, (x1 - x0) / 40)
        let stepY = max(1, (y1 - y0) / 40)

        var buckets: [UInt32: (count: Int, pixel: PixelColorInfo)] = [:]
        var y = y0
        while y <= y1 {
            var x = x0
            while x <= x1 {
                let p = buffer.pixel(x: x, y: y)
                // Quantize into 5-bit buckets to locate dominant background & foreground
                let key = (UInt32(p.r >> 3) << 10) | (UInt32(p.g >> 3) << 5) | UInt32(p.b >> 3)
                if let existing = buckets[key] {
                    buckets[key] = (existing.count + 1, existing.pixel)
                } else {
                    buckets[key] = (1, p)
                }
                x += stepX
            }
            y += stepY
        }

        let sorted = buckets.values.sorted { $0.count > $1.count }
        guard let bg = sorted.first?.pixel else { return nil }

        // Find the most distinct / high-contrast color among top buckets
        var fg = bg
        var bestScore = 0.0
        for candidate in sorted.prefix(24) {
            let ratio = wcagContrastRatio(candidate.pixel, bg)
            if ratio > bestScore {
                bestScore = ratio
                fg = candidate.pixel
            }
        }
        return ContrastReport(
            wcagRatio: wcagContrastRatio(fg, bg),
            apcaLc: apcaContrastLc(foreground: fg, background: bg),
            foreground: fg,
            background: bg
        )
    }

    // MARK: - Screen Ruler Raycasting

    static func measureRuler(
        in buffer: BitmapBuffer,
        at point: CGPoint,
        sensitivity: Double,
        outerBounds: Bool
    ) -> RulerMeasurement {
        let sx = max(0, min(buffer.width - 1, Int(round(point.x))))
        let sy = max(0, min(buffer.height - 1, Int(round(point.y))))
        let ref = buffer.pixel(x: sx, y: sy)

        func differs(_ p: PixelColorInfo) -> Bool {
            let dr = Double(Int(p.r) - Int(ref.r))
            let dg = Double(Int(p.g) - Int(ref.g))
            let db = Double(Int(p.b) - Int(ref.b))
            return sqrt(dr * dr + dg * dg + db * db) > sensitivity
        }

        func cast(dx: Int, dy: Int) -> Int {
            var x = sx
            var y = sy
            var steps = 0
            if !outerBounds {
                while true {
                    let nx = x + dx
                    let ny = y + dy
                    if nx < 0 || nx >= buffer.width || ny < 0 || ny >= buffer.height { break }
                    if differs(buffer.pixel(x: nx, y: ny)) { break }
                    x = nx
                    y = ny
                    steps += 1
                }
            } else {
                // Skip across current edge first, then find outer extent of enclosing band
                var crossedEdge = false
                while true {
                    let nx = x + dx
                    let ny = y + dy
                    if nx < 0 || nx >= buffer.width || ny < 0 || ny >= buffer.height { break }
                    let p = buffer.pixel(x: nx, y: ny)
                    if !crossedEdge {
                        if differs(p) {
                            crossedEdge = true
                        }
                    } else {
                        if !differs(p) { break }
                    }
                    x = nx
                    y = ny
                    steps += 1
                    if steps > max(buffer.width, buffer.height) { break }
                }
            }
            return steps
        }

        let leftSteps = cast(dx: -1, dy: 0)
        let rightSteps = cast(dx: 1, dy: 0)
        let upSteps = cast(dx: 0, dy: -1)
        let downSteps = cast(dx: 0, dy: 1)

        return RulerMeasurement(
            origin: CGPoint(x: sx, y: sy),
            leftX: CGFloat(sx - leftSteps),
            rightX: CGFloat(sx + rightSteps + 1),
            topY: CGFloat(sy - upSteps),
            bottomY: CGFloat(sy + downSteps + 1)
        )
    }

    // MARK: - Monotone Object Auto-Select (Unbounded Flood-Fill)

    static func floodFillBoundingBox(
        in buffer: BitmapBuffer,
        seedPoint: CGPoint,
        tolerance: Double = 14.0
    ) -> CGRect {
        let sx = max(0, min(buffer.width - 1, Int(round(seedPoint.x))))
        let sy = max(0, min(buffer.height - 1, Int(round(seedPoint.y))))
        let seed = buffer.pixel(x: sx, y: sy)

        let w = buffer.width
        let h = buffer.height
        var visited = [Bool](repeating: false, count: w * h)
        var stack: [(Int, Int)] = [(sx, sy)]
        stack.reserveCapacity(4096)
        visited[sy * w + sx] = true

        var minX = sx, maxX = sx, minY = sy, maxY = sy
        let tolSq = tolerance * tolerance

        while let (cx, cy) = stack.popLast() {
            if cx < minX { minX = cx }
            if cx > maxX { maxX = cx }
            if cy < minY { minY = cy }
            if cy > maxY { maxY = cy }

            let neighbors = [(cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)]
            for (nx, ny) in neighbors {
                guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                let idx = ny * w + nx
                if visited[idx] { continue }
                let p = buffer.pixel(x: nx, y: ny)
                let dr = Double(Int(p.r) - Int(seed.r))
                let dg = Double(Int(p.g) - Int(seed.g))
                let db = Double(Int(p.b) - Int(seed.b))
                let da = Double(Int(p.a) - Int(seed.a))
                if dr * dr + dg * dg + db * db + da * da <= tolSq {
                    visited[idx] = true
                    stack.append((nx, ny))
                }
            }
        }

        return CGRect(
            x: CGFloat(minX),
            y: CGFloat(minY),
            width: CGFloat(maxX - minX + 1),
            height: CGFloat(maxY - minY + 1)
        )
    }

    /// Snaps a single edge (0=left, 1=right, 2=top, 3=bottom) of `rect` inward or outward to the nearest color contrast boundary.
    static func adjustSingleEdge(
        in buffer: BitmapBuffer,
        rect: CGRect,
        edge: Int,
        sensitivity: Double = 18.0
    ) -> CGRect {
        var r = rect
        let midY = max(0, min(buffer.height - 1, Int(round(r.midY))))
        let midX = max(0, min(buffer.width - 1, Int(round(r.midX))))

        switch edge {
        case 0: // left
            var x = max(1, min(buffer.width - 2, Int(round(r.minX))))
            let ref = buffer.pixel(x: x, y: midY)
            while x > 0 && colorDist(buffer.pixel(x: x - 1, y: midY), ref) < sensitivity { x -= 1 }
            r.origin.x = CGFloat(x)
            r.size.width = max(4, rect.maxX - CGFloat(x))
        case 1: // right
            var x = max(1, min(buffer.width - 2, Int(round(r.maxX))))
            let ref = buffer.pixel(x: x, y: midY)
            while x < buffer.width - 1 && colorDist(buffer.pixel(x: x + 1, y: midY), ref) < sensitivity { x += 1 }
            r.size.width = max(4, CGFloat(x + 1) - r.origin.x)
        case 2: // top (minY in pixel space)
            var y = max(1, min(buffer.height - 2, Int(round(r.minY))))
            let ref = buffer.pixel(x: midX, y: y)
            while y > 0 && colorDist(buffer.pixel(x: midX, y: y - 1), ref) < sensitivity { y -= 1 }
            r.origin.y = CGFloat(y)
            r.size.height = max(4, rect.maxY - CGFloat(y))
        case 3: // bottom
            var y = max(1, min(buffer.height - 2, Int(round(r.maxY))))
            let ref = buffer.pixel(x: midX, y: y)
            while y < buffer.height - 1 && colorDist(buffer.pixel(x: midX, y: y + 1), ref) < sensitivity { y += 1 }
            r.size.height = max(4, CGFloat(y + 1) - r.origin.y)
        default:
            break
        }
        return r
    }

    private static func colorDist(_ a: PixelColorInfo, _ b: PixelColorInfo) -> Double {
        let dr = Double(Int(a.r) - Int(b.r))
        let dg = Double(Int(a.g) - Int(b.g))
        let db = Double(Int(a.b) - Int(b.b))
        return sqrt(dr * dr + dg * dg + db * db)
    }
}
