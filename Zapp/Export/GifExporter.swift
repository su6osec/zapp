import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum GifExporter {
    static func exportAnimatedGIF(
        frames: [CGImage],
        frameDelays: [Double],
        to url: URL,
        loopCount: Int = 0
    ) throws {
        guard !frames.isEmpty else {
            throw NSError(domain: "ZappGIF", code: 1, userInfo: [NSLocalizedDescriptionKey: "No frames to export."])
        }
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw NSError(domain: "ZappGIF", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unable to create GIF destination."])
        }

        let gifFileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: loopCount
            ]
        ]
        CGImageDestinationSetProperties(dest, gifFileProps as CFDictionary)

        for (index, frame) in frames.enumerated() {
            let delay = index < frameDelays.count ? frameDelays[index] : 0.8
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ]
            CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
        }

        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "ZappGIF", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize GIF."])
        }
    }

    static func exportBeforeAfterGIF(
        before: CGImage,
        after: CGImage,
        to url: URL,
        delaySeconds: Double = 1.0
    ) throws {
        try exportAnimatedGIF(frames: [before, after], frameDelays: [delaySeconds, delaySeconds], to: url)
    }
}
