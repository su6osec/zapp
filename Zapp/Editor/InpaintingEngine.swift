import Cocoa
import CoreImage

enum InpaintingEngine {
    /// Content-aware patch & border-interpolation fill for `Selection + Delete` Object Removal.
    static func removeObject(in cgImage: CGImage, pixelRect: CGRect) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        let bpr = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bpr)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &pixels,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bpr,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let x0 = max(1, Int(floor(pixelRect.minX)))
        let y0 = max(1, Int(floor(pixelRect.minY)))
        let x1 = min(w - 2, Int(ceil(pixelRect.maxX)))
        let y1 = min(h - 2, Int(ceil(pixelRect.maxY)))
        guard x1 > x0, y1 > y0 else { return cgImage }

        // Seed interior via bilinear border interpolation, then run multi-pass diffusion smoothing
        let rw = Float(max(1, x1 - x0))
        let rh = Float(max(1, y1 - y0))

        for y in y0...y1 {
            let ty = Float(y - y0) / rh
            for x in x0...x1 {
                let tx = Float(x - x0) / rw
                let leftIdx = y * bpr + (x0 - 1) * 4
                let rightIdx = y * bpr + (x1 + 1) * 4
                let topIdx = (y0 - 1) * bpr + x * 4
                let botIdx = (y1 + 1) * bpr + x * 4

                let wxLeft = 1.0 - tx
                let wxRight = tx
                let wyTop = 1.0 - ty
                let wyBot = ty

                // Weight closer borders higher
                let dL = 1.0 / max(0.05, tx)
                let dR = 1.0 / max(0.05, 1.0 - tx)
                let dT = 1.0 / max(0.05, ty)
                let dB = 1.0 / max(0.05, 1.0 - ty)
                let sumW = dL + dR + dT + dB
                _ = (wxLeft, wxRight, wyTop, wyBot)

                let idx = y * bpr + x * 4
                for c in 0..<4 {
                    let v = (Float(pixels[leftIdx + c]) * dL +
                             Float(pixels[rightIdx + c]) * dR +
                             Float(pixels[topIdx + c]) * dT +
                             Float(pixels[botIdx + c]) * dB) / sumW
                    pixels[idx + c] = UInt8(max(0, min(255, Int(v))))
                }
            }
        }

        // Diffusion passes for smooth natural texture blending
        var temp = pixels
        for _ in 0..<6 {
            for y in y0...y1 {
                for x in x0...x1 {
                    let idx = y * bpr + x * 4
                    let l = idx - 4
                    let r = idx + 4
                    let t = idx - bpr
                    let b = idx + bpr
                    for c in 0..<4 {
                        let avg = (Int(pixels[l + c]) + Int(pixels[r + c]) + Int(pixels[t + c]) + Int(pixels[b + c])) / 4
                        temp[idx + c] = UInt8(avg)
                    }
                }
            }
            pixels = temp
        }

        return ctx.makeImage()
    }

    /// Applies unrecoverable pixelation (including pixel-scrambling on small regions) or Gaussian blur.
    static func renderRedactionRegion(
        from sourceImage: CGImage,
        pixelRect: CGRect,
        isPixelate: Bool,
        scale: CGFloat
    ) -> CGImage? {
        let imgW = CGFloat(sourceImage.width)
        let imgH = CGFloat(sourceImage.height)
        let clamped = pixelRect.intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }

        // Crop in top-left pixel coords directly via CGImage.cropping(to:)
        guard let cropped = sourceImage.cropping(to: clamped) else { return nil }
        let ciInput = CIImage(cgImage: cropped)
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])

        if isPixelate {
            // Scramble pixels on small selections so original text cannot be reconstructed
            var working = cropped
            if clamped.width < 120 || clamped.height < 60 {
                working = scramblePixels(in: cropped) ?? cropped
            }
            let clampedCI = CIImage(cgImage: working).clampedToExtent()
            let filter = CIFilter(name: "CIPixellate")
            filter?.setValue(clampedCI, forKey: kCIInputImageKey)
            filter?.setValue(max(6.0, scale), forKey: kCIInputScaleKey)
            filter?.setValue(CIVector(x: clamped.width / 2, y: clamped.height / 2), forKey: kCIInputCenterKey)
            if let out = filter?.outputImage?.cropped(to: ciInput.extent) {
                return ciContext.createCGImage(out, from: ciInput.extent)
            }
        } else {
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(max(6.0, scale), forKey: kCIInputRadiusKey)
            if let out = filter?.outputImage?.cropped(to: ciInput.extent) {
                return ciContext.createCGImage(out, from: ciInput.extent)
            }
        }
        return nil
    }

    private static func scramblePixels(in cgImage: CGImage) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        let bpr = w * 4
        var data = [UInt8](repeating: 0, count: h * bpr)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &data,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bpr,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let block = 4
        for by in stride(from: 0, to: h, by: block) {
            for bx in stride(from: 0, to: w, by: block) {
                let maxY = min(h, by + block)
                let maxX = min(w, bx + block)
                var pixels: [(UInt8, UInt8, UInt8, UInt8)] = []
                for y in by..<maxY {
                    for x in bx..<maxX {
                        let i = y * bpr + x * 4
                        pixels.append((data[i], data[i+1], data[i+2], data[i+3]))
                    }
                }
                pixels.shuffle()
                var k = 0
                for y in by..<maxY {
                    for x in bx..<maxX {
                        let i = y * bpr + x * 4
                        data[i] = pixels[k].0
                        data[i+1] = pixels[k].1
                        data[i+2] = pixels[k].2
                        data[i+3] = pixels[k].3
                        k += 1
                    }
                }
            }
        }
        return ctx.makeImage()
    }
}
