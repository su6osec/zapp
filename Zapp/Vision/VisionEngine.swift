import Cocoa
import Vision
import CoreImage

struct OCRTextBox {
    let text: String
    /// Normalized Vision rect (origin bottom-left, 0...1) converted to top-left pixel rect
    let pixelRect: CGRect
}

struct VisionOCRResult {
    let rawText: String
    let formattedText: String
    let qrPayloads: [String]
    let textBoxes: [OCRTextBox]
}

enum VisionEngine {
    static let availableLanguages: [(code: String, name: String)] = [
        ("en-US", "English"),
        ("fr-FR", "French"),
        ("de-DE", "German"),
        ("es-ES", "Spanish"),
        ("it-IT", "Italian"),
        ("pt-BR", "Portuguese"),
        ("zh-Hans", "Chinese (Simplified)"),
        ("zh-Hant", "Chinese (Traditional)"),
        ("ja-JP", "Japanese"),
        ("ko-KR", "Korean"),
        ("uk-UA", "Ukrainian"),
        ("ru-RU", "Russian")
    ]

    static func recognizeTextAndBarcodes(
        in cgImage: CGImage,
        languages: [String] = AppSettings.shared.ocrLanguages,
        removeLineBreaks: Bool = AppSettings.shared.ocrRemoveLineBreaks,
        cleanDoubleSpaces: Bool = AppSettings.shared.ocrCleanDoubleSpaces
    ) async throws -> VisionOCRResult {
        try await Task.detached(priority: .userInitiated) {
            let width = CGFloat(cgImage.width)
            let height = CGFloat(cgImage.height)

            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = true
            if !languages.isEmpty {
                textRequest.recognitionLanguages = languages
            }

            let barcodeRequest = VNDetectBarcodesRequest()

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([textRequest, barcodeRequest])

            var lines: [String] = []
            var boxes: [OCRTextBox] = []

            if let results = textRequest.results {
                for obs in results {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    lines.append(candidate.string)
                    let bb = obs.boundingBox
                    // Convert normalized bottom-left to top-left pixel rect
                    let pixelRect = CGRect(
                        x: bb.origin.x * width,
                        y: (1.0 - bb.origin.y - bb.height) * height,
                        width: bb.width * width,
                        height: bb.height * height
                    )
                    boxes.append(OCRTextBox(text: candidate.string, pixelRect: pixelRect))
                }
            }

            let qrPayloads: [String] = (barcodeRequest.results ?? [])
                .compactMap { $0.payloadStringValue }

            let rawText = lines.joined(separator: "\n")
            var formatted = rawText
            if removeLineBreaks {
                formatted = formatted
                    .replacingOccurrences(of: "-\n", with: "")
                    .replacingOccurrences(of: "\n", with: " ")
            }
            if cleanDoubleSpaces {
                while formatted.contains("  ") {
                    formatted = formatted.replacingOccurrences(of: "  ", with: " ")
                }
            }

            return VisionOCRResult(
                rawText: rawText,
                formattedText: formatted.trimmingCharacters(in: .whitespacesAndNewlines),
                qrPayloads: qrPayloads,
                textBoxes: boxes
            )
        }.value
    }

    /// Detects sensitive secrets (emails, phone numbers, API keys, JWTs, IPv4s) and returns top-left pixel rects to redact.
    static func detectSecretBoundingBoxes(in cgImage: CGImage) async throws -> [CGRect] {
        let ocr = try await recognizeTextAndBarcodes(in: cgImage, removeLineBreaks: false, cleanDoubleSpaces: false)
        var rects: [CGRect] = []

        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue | NSTextCheckingResult.CheckingType.link.rawValue)
        let patterns: [String] = [
            #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, // Email
            #"\bsk-[A-Za-z0-9_\-]{16,}\b"#,                      // OpenAI / Stripe keys
            #"\bAKIA[0-9A-Z]{16}\b"#,                            // AWS Access Key ID
            #"\bghp_[A-Za-z0-9]{30,}\b"#,                        // GitHub token
            #"\beyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\b"#, // JWT
            #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#,                     // IPv4
            #"\b(?:\+?1[-.\s]?)?\(?\d{3}\)?[-.\s]?\d{3}[-.\s]?\d{4}\b"# // Phone
        ]
        let regexes = patterns.compactMap { try? NSRegularExpression(pattern: $0, options: []) }

        for box in ocr.textBoxes {
            let line = box.text
            let fullRange = NSRange(location: 0, length: (line as NSString).length)
            var matched = false

            if let detector {
                let matches = detector.matches(in: line, options: [], range: fullRange)
                for m in matches {
                    if m.resultType == .phoneNumber {
                        matched = true
                    } else if let url = m.url, url.scheme == "mailto" {
                        matched = true
                    }
                }
            }

            if !matched {
                for regex in regexes {
                    if regex.firstMatch(in: line, options: [], range: fullRange) != nil {
                        matched = true
                        break
                    }
                }
            }

            if matched {
                rects.append(box.pixelRect.insetBy(dx: -4, dy: -2))
            }
        }
        return rects
    }

    /// Returns character/word-level glyph bounding boxes inside a specific pixel region for Text-Only Blur/Erase.
    static func detectTextBoxes(in cgImage: CGImage, restrictedToPixelRect region: CGRect) async throws -> [CGRect] {
        let ocr = try await recognizeTextAndBarcodes(in: cgImage, removeLineBreaks: false, cleanDoubleSpaces: false)
        return ocr.textBoxes
            .map { $0.pixelRect.insetBy(dx: -2, dy: -2) }
            .filter { $0.intersects(region) }
            .map { $0.intersection(region) }
    }

    /// Subject Lift (`Cmd+Shift+B`): Uses Apple Vision VNGenerateForegroundInstanceMaskRequest to isolate subject onto transparent alpha layer.
    static func liftForegroundSubject(from cgImage: CGImage) async throws -> CGImage {
        try await Task.detached(priority: .userInitiated) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            guard let result = request.results?.first else {
                throw NSError(domain: "ZappVision", code: 404, userInfo: [NSLocalizedDescriptionKey: "No foreground subject detected."])
            }

            let pixelBuffer = try result.generateMaskedImage(
                ofInstances: result.allInstances,
                from: handler,
                croppedToInstancesExtent: false
            )
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let ciContext = CIContext(options: [.useSoftwareRenderer: false])
            guard let output = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
                throw NSError(domain: "ZappVision", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to render masked subject."])
            }
            return output
        }.value
    }
}
