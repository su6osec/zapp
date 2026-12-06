import Cocoa
import ImageIO
import UniformTypeIdentifiers

enum ExportManager {
    /// Normalizes any CGImage into an upright 8-bpc sRGB RGBA bitmap so clipboard, preview, and compositor never produce blank output.
    static func normalizedSRGBImage(from cgImage: CGImage) -> CGImage {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0,
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return cgImage
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? cgImage
    }

    static func copyToClipboard(cgImage: CGImage) {
        let normalized = normalizedSRGBImage(from: cgImage)
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()

        if let pngData = encodeImageData(normalized, utType: UTType.png.identifier as CFString) {
            item.setData(pngData, forType: .png)
        } else if let png = NSBitmapImageRep(cgImage: normalized).representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }

        if let tiffData = encodeImageData(normalized, utType: UTType.tiff.identifier as CFString) {
            item.setData(tiffData, forType: .tiff)
        } else if let tiff = NSBitmapImageRep(cgImage: normalized).tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }

        pb.writeObjects([item])
    }

    static func imageFromClipboard() -> CGImage? {
        let pb = NSPasteboard.general

        // 1. Prefer copied image files (e.g. Finder ⌘C on Desktop) before icon TIFF previews
        let urlOptions: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: urlOptions) as? [URL] {
            for url in urls {
                if let cg = decodeCGImage(fromURL: url) {
                    return normalizedSRGBImage(from: cg)
                }
            }
        }

        // 2. Decode raw clipboard image bytes in priority order using ImageIO (handles PNG, TIFF, JPEG, HEIC, WebP, GIF)
        let candidateTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType(UTType.png.identifier),
            NSPasteboard.PasteboardType(UTType.tiff.identifier),
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType(UTType.gif.identifier),
            NSPasteboard.PasteboardType(UTType.bmp.identifier),
            NSPasteboard.PasteboardType(UTType.image.identifier)
        ]

        for pItem in pb.pasteboardItems ?? [] {
            for type in candidateTypes {
                if let data = pItem.data(forType: type), let cg = decodeCGImage(fromData: data) {
                    return normalizedSRGBImage(from: cg)
                }
            }
        }
        for type in candidateTypes {
            if let data = pb.data(forType: type), let cg = decodeCGImage(fromData: data) {
                return normalizedSRGBImage(from: cg)
            }
        }

        // 3. Fallback through NSImage -> rendered into an explicit sRGB CGContext
        if let nsImg = NSImage(pasteboard: pb) {
            let targetSize = resolvedPixelSize(for: nsImg)
            if targetSize.width > 0, targetSize.height > 0,
               let cs = CGColorSpace(name: CGColorSpace.sRGB),
               let ctx = CGContext(
                data: nil,
                width: Int(targetSize.width),
                height: Int(targetSize.height),
                bitsPerComponent: 8,
                bytesPerRow: Int(targetSize.width) * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
               ) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                nsImg.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
                NSGraphicsContext.restoreGraphicsState()
                if let cg = ctx.makeImage() {
                    return cg
                }
            }
            if let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return normalizedSRGBImage(from: cg)
            }
        }

        return nil
    }

    private static func encodeImageData(_ cgImage: CGImage, utType: CFString) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, utType, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func decodeCGImage(fromData data: Data) -> CGImage? {
        guard !data.isEmpty,
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = decodePrimaryImage(from: src) else { return nil }
        return normalizedSRGBImage(from: cg)
    }

    private static func decodeCGImage(fromURL url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decodePrimaryImage(from: src)
    }

    private static func decodePrimaryImage(from src: CGImageSource) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let orientation = props[kCGImagePropertyOrientation] as? UInt32,
           orientation != 1,
           let oriented = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return oriented
        }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func resolvedPixelSize(for nsImage: NSImage) -> CGSize {
        var best = CGSize.zero
        for rep in nsImage.representations {
            let pw = rep.pixelsWide > 0 ? CGFloat(rep.pixelsWide) : rep.size.width
            let ph = rep.pixelsHigh > 0 ? CGFloat(rep.pixelsHigh) : rep.size.height
            if pw * ph > best.width * best.height {
                best = CGSize(width: pw, height: ph)
            }
        }
        if best.width > 0 && best.height > 0 { return best }
        return nsImage.size
    }

    static func copyTextToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    static func expandFilenameTemplate(
        template: String,
        sourceAppName: String,
        width: Int,
        height: Int,
        mediaType: String = "Screenshot",
        numberValue: Int? = nil
    ) -> String {
        let now = Date()
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH-mm-ss"
        let monthFmt = DateFormatter()
        monthFmt.dateFormat = "yyyy-MM"

        let safeApp = sourceAppName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let seqNum = max(1, numberValue ?? AppSettings.shared.filenameNextNumber)
        let seqStr = String(format: "%03d", seqNum)

        var name = template.isEmpty ? "Zapp {date} at {time}" : template
        name = name.replacingOccurrences(of: "{date}", with: dateFmt.string(from: now))
        name = name.replacingOccurrences(of: "{time}", with: timeFmt.string(from: now))
        name = name.replacingOccurrences(of: "{month}", with: monthFmt.string(from: now))
        name = name.replacingOccurrences(of: "{number}", with: seqStr)
        name = name.replacingOccurrences(of: "{type}", with: mediaType)
        name = name.replacingOccurrences(of: "{app}", with: safeApp.isEmpty ? "Screen" : safeApp)
        name = name.replacingOccurrences(of: "{w}x{h}", with: "\(width)x\(height)")
        name = name.replacingOccurrences(of: "{w}", with: "\(width)")
        name = name.replacingOccurrences(of: "{h}", with: "\(height)")
        return sanitizeFilenameComponent(name)
    }

    private static func sanitizeFilenameComponent(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "..", with: "-")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Zapp Capture" : cleaned
    }

    static func generateConfiguredFilename(
        sourceAppName: String,
        width: Int,
        height: Int,
        mediaType: String = "Screenshot",
        incrementCounter: Bool = false
    ) -> String {
        let settings = AppSettings.shared
        let sep = settings.filenameSeparator.character
        let tags = settings.effectiveFilenameTags
        let prefix = settings.filenamePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTemplate = (prefix.isEmpty && tags.isEmpty)
            ? settings.filenameTemplate
            : ((prefix.isEmpty ? [] : [prefix]) + tags.map(\.tokenString)).joined(separator: sep)

        let usesNumber = tags.contains(.number) || rawTemplate.contains("{number}")
        let currentNumber = max(1, settings.filenameNextNumber)
        let expanded = expandFilenameTemplate(
            template: rawTemplate,
            sourceAppName: sourceAppName,
            width: width,
            height: height,
            mediaType: mediaType,
            numberValue: currentNumber
        )
        if incrementCounter && usesNumber {
            settings.filenameNextNumber = currentNumber + 1
        }
        return expanded
    }

    static func previewFilenames() -> (screenshot: String, video: String) {
        let settings = AppSettings.shared
        let sampleW = settings.downscaleTo1x ? 735 : 1470
        let sampleH = settings.downscaleTo1x ? 478 : 956
        let shotBase = generateConfiguredFilename(
            sourceAppName: "Terminal",
            width: sampleW,
            height: sampleH,
            mediaType: "Screenshot",
            incrementCounter: false
        )
        let shotExt: String
        switch settings.exportFormat {
        case .auto, .png: shotExt = "png"
        case .jpeg: shotExt = "jpg"
        case .webp: shotExt = "webp"
        case .heic: shotExt = "heic"
        }

        let vidBase = generateConfiguredFilename(
            sourceAppName: "Recording",
            width: 1920,
            height: 1080,
            mediaType: "Video",
            incrementCounter: false
        )
        let vidExt = (settings.recordingFormat == "gif") ? "gif" : "mp4"
        return ("\(shotBase).\(shotExt)", "\(vidBase).\(vidExt)")
    }

    /// Determines PNG (text/UI heavy, crisp edges) vs JPEG (graphic/photo heavy) when `exportFormat == .auto`.
    static func resolveFormat(for cgImage: CGImage, mode: ExportFormatMode = AppSettings.shared.exportFormat) -> (ext: String, uti: CFString, mime: String) {
        switch mode {
        case .png:
            return ("png", UTType.png.identifier as CFString, "image/png")
        case .jpeg:
            return ("jpg", UTType.jpeg.identifier as CFString, "image/jpeg")
        case .webp:
            return ("webp", "org.webmproject.webp" as CFString, "image/webp")
        case .heic:
            return ("heic", UTType.heic.identifier as CFString, "image/heic")
        case .auto:
            if isLikelyTextOrUI(cgImage) {
                return ("png", UTType.png.identifier as CFString, "image/png")
            } else {
                return ("jpg", UTType.jpeg.identifier as CFString, "image/jpeg")
            }
        }
    }

    private static func isLikelyTextOrUI(_ cgImage: CGImage) -> Bool {
        // Sample pixels for transparency or flat runs -> preserve alpha & crisp text with lossless PNG
        guard let buf = BitmapBuffer(cgImage: cgImage) else { return true }
        let corners = [
            buf.pixel(x: 0, y: 0),
            buf.pixel(x: max(0, buf.width - 1), y: 0),
            buf.pixel(x: 0, y: max(0, buf.height - 1)),
            buf.pixel(x: max(0, buf.width - 1), y: max(0, buf.height - 1))
        ]
        if corners.contains(where: { $0.a < 255 }) {
            return true
        }
        let stepX = max(1, buf.width / 48)
        let stepY = max(1, buf.height / 48)
        var exactMatches = 0
        var total = 0
        var y = 0
        while y < buf.height {
            var x = stepX
            while x < buf.width {
                let a = buf.pixel(x: x - stepX, y: y)
                let b = buf.pixel(x: x, y: y)
                if b.a < 255 {
                    return true
                }
                if a.r == b.r && a.g == b.g && a.b == b.b {
                    exactMatches += 1
                }
                total += 1
                x += stepX
            }
            y += stepY
        }
        guard total > 0 else { return true }
        return Double(exactMatches) / Double(total) > 0.35
    }

    static func downscaleIfNeeded(_ cgImage: CGImage, force1x: Bool = AppSettings.shared.downscaleTo1x) -> CGImage {
        guard force1x, cgImage.width > 2, cgImage.height > 2 else { return cgImage }
        let newW = max(1, cgImage.width / 2)
        let newH = max(1, cgImage.height / 2)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: newW * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return cgImage }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? cgImage
    }

    static func encode(
        cgImage: CGImage,
        mode: ExportFormatMode = AppSettings.shared.exportFormat,
        explicitExtension: String? = nil,
        downscale1x: Bool = AppSettings.shared.downscaleTo1x
    ) throws -> (data: Data, ext: String, mime: String) {
        let prepared = downscaleIfNeeded(cgImage, force1x: downscale1x)

        let resolved: (ext: String, uti: CFString, mime: String)
        if let ext = explicitExtension {
            switch ext.lowercased() {
            case "jpg", "jpeg":
                resolved = (ext, UTType.jpeg.identifier as CFString, "image/jpeg")
            case "webp":
                resolved = (ext, "org.webmproject.webp" as CFString, "image/webp")
            case "heic":
                resolved = (ext, UTType.heic.identifier as CFString, "image/heic")
            case "tiff", "tif":
                resolved = (ext, UTType.tiff.identifier as CFString, "image/tiff")
            default:
                resolved = (ext, UTType.png.identifier as CFString, "image/png")
            }
        } else {
            resolved = resolveFormat(for: prepared, mode: mode)
        }

        let mutableData = NSMutableData()
        var targetUTI = resolved.uti
        var targetExt = resolved.ext
        var targetMime = resolved.mime

        var dest = CGImageDestinationCreateWithData(mutableData, targetUTI, 1, nil)
        if dest == nil {
            // Graceful fallback to PNG if system lacks e.g. WebP encoder
            targetUTI = UTType.png.identifier as CFString
            targetExt = "png"
            targetMime = "image/png"
            dest = CGImageDestinationCreateWithData(mutableData, targetUTI, 1, nil)
        }
        guard let finalDest = dest else {
            throw NSError(domain: "ZappExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to initialize image encoder."])
        }

        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.90
        ]
        if downscale1x {
            props[kCGImagePropertyDPIWidth] = 144
            props[kCGImagePropertyDPIHeight] = 144
        }

        CGImageDestinationAddImage(finalDest, prepared, props as CFDictionary)
        guard CGImageDestinationFinalize(finalDest) else {
            throw NSError(domain: "ZappExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "Image encoding failed."])
        }

        return (mutableData as Data, targetExt, targetMime)
    }

    static func saveToDefaultFolder(
        cgImage: CGImage,
        sourceAppName: String,
        overrideFileURL: URL? = nil
    ) throws -> URL {
        if let overrideURL = overrideFileURL {
            let rawExt = overrideURL.pathExtension
            let encoded = try encode(cgImage: cgImage, explicitExtension: rawExt.isEmpty ? "png" : rawExt)
            try encoded.data.write(to: overrideURL, options: .atomic)
            return overrideURL
        }

        let folder = AppSettings.shared.resolveSaveFolderURL()
        let encoded = try encode(cgImage: cgImage)
        let base = generateConfiguredFilename(
            sourceAppName: sourceAppName,
            width: cgImage.width,
            height: cgImage.height,
            mediaType: "Screenshot",
            incrementCounter: true
        )
        var targetURL = folder.appendingPathComponent("\(base).\(encoded.ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: targetURL.path) {
            targetURL = folder.appendingPathComponent("\(base) (\(counter)).\(encoded.ext)")
            counter += 1
        }
        try encoded.data.write(to: targetURL, options: .atomic)
        return targetURL
    }

    static func saveWithPanel(
        cgImage: CGImage,
        sourceAppName: String,
        parentWindow: NSWindow?
    ) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let defaultExt = resolveFormat(for: cgImage).ext
        let base = generateConfiguredFilename(
            sourceAppName: sourceAppName,
            width: cgImage.width,
            height: cgImage.height,
            mediaType: "Screenshot",
            incrementCounter: false
        )
        panel.nameFieldStringValue = "\(base).\(defaultExt)"
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false

        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, var url = panel.url else { return }
            // Preserve user's exact extension case when Save As extension case preservation is enabled
            let typedName = panel.nameFieldStringValue
            if AppSettings.shared.preserveSaveAsCase,
               let typedExt = (typedName as NSString).pathExtension as String?,
               !typedExt.isEmpty,
               url.pathExtension.lowercased() == typedExt.lowercased(),
               url.pathExtension != typedExt {
                let stem = url.deletingPathExtension()
                url = stem.appendingPathExtension(typedExt)
            }
            do {
                let ext = url.pathExtension.isEmpty ? defaultExt : url.pathExtension
                let encoded = try encode(cgImage: cgImage, explicitExtension: ext)
                try encoded.data.write(to: url, options: .atomic)
                ToastHUD.shared.show(message: "Saved", subtitle: url.lastPathComponent)
            } catch {
                ToastHUD.shared.show(message: "Save Failed", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
            }
        }

        if let parentWindow {
            panel.beginSheetModal(for: parentWindow, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    static func writeTemporaryPNG(cgImage: CGImage, filename: String = "ZappCapture.png") -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        guard let encoded = try? encode(cgImage: cgImage, mode: .png, downscale1x: false) else { return nil }
        try? encoded.data.write(to: url, options: .atomic)
        return url
    }
}
