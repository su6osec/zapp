import Cocoa
import CoreGraphics

enum EditorTool: String, CaseIterable, Codable, Identifiable {
    case select
    case sliceCutout
    case arrow
    case rectangle
    case oval
    case pen
    case highlighter
    case spotlight
    case stepCounter
    case text
    case callout
    case keycap
    case magnifier
    case pixelate
    case blur
    case textBlur
    case ruler

    var id: String { rawValue }

    var label: String {
        switch self {
        case .select: return "Select / Crop"
        case .sliceCutout: return "Slice Cutout"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .oval: return "Oval"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .spotlight: return "Spotlight"
        case .stepCounter: return "Step"
        case .text: return "Text"
        case .callout: return "Callout"
        case .keycap: return "Keycap Badge"
        case .magnifier: return "Magnifier"
        case .pixelate: return "Redact"
        case .blur: return "Blur"
        case .textBlur: return "Text Erase"
        case .ruler: return "Ruler"
        }
    }

    var symbolName: String {
        switch self {
        case .select: return "crop"
        case .sliceCutout: return "scissors"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .spotlight: return "flashlight.on.fill"
        case .stepCounter: return "1.circle.fill"
        case .text: return "textformat"
        case .callout: return "bubble.left.fill"
        case .keycap: return "command.square.fill"
        case .magnifier: return "magnifyingglass"
        case .pixelate: return "checkerboard.rectangle"
        case .blur: return "eye.slash"
        case .textBlur: return "text.viewfinder"
        case .ruler: return "ruler"
        }
    }

    var tooltip: String {
        switch self {
        case .select: return "Crop & Select (V) — Drag to crop, copy, pixelate, or erase an area; click annotations to move & resize"
        case .sliceCutout: return "Slice & Cutout — Freely select any area, row band, or column band, adjust edges, and cut cleanly"
        case .arrow: return "Arrow (A) — Point at UI elements (hold ⇧ to snap 45°, drag yellow midpoint to curve)"
        case .rectangle: return "Rectangle (R) — Draw highlight frames (hold ⇧ for square)"
        case .oval: return "Oval (O) — Circle buttons or icons (hold ⇧ for circle)"
        case .pen: return "Freehand Pen (P) — Draw smooth variable-width ink strokes"
        case .highlighter: return "Highlighter (H) — Mark text or UI cleanly (hold ⇧ for straight line)"
        case .spotlight: return "Spotlight — Dim the surroundings to draw focus to one area"
        case .stepCounter: return "Step Counter (N) — Click to stamp numbered callouts (1, 2, 3…)"
        case .text: return "Text & Callout (T) — Click to type a label; toggle Background Pill or Pointer Tail below"
        case .callout: return "Callout Bubble — Add a speech bubble with a pointer tail"
        case .keycap: return "Keycap Badge — Stamp styled keyboard shortcut badges"
        case .magnifier: return "Zoom Lens (M) — Drag a magnified lens over fine UI details"
        case .pixelate: return "Redact — Pixelate or Blur (B) — Switch between Mosaic Pixelate & Smooth Blur below"
        case .blur: return "Redact Blur (B) — Smoothly blur sensitive areas or text"
        case .textBlur: return "Text Erase — Drag over text to blur or remove it cleanly"
        case .ruler: return "Pixel Ruler — Measure pixel distances and spacing"
        }
    }
}

struct CodableColor: Codable, Equatable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat

    init(nsColor: NSColor) {
        let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
        r = converted.redComponent
        g = converted.greenComponent
        b = converted.blueComponent
        a = converted.alphaComponent
    }

    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(hex: String) {
        var clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("#") { clean.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&rgb)
        if clean.count == 6 {
            r = CGFloat((rgb >> 16) & 0xFF) / 255.0
            g = CGFloat((rgb >> 8) & 0xFF) / 255.0
            b = CGFloat(rgb & 0xFF) / 255.0
            a = 1.0
        } else {
            r = 1; g = 0.23; b = 0.19; a = 1
        }
    }

    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var cgColor: CGColor {
        nsColor.cgColor
    }
}

enum ArrowStyle: String, Codable, CaseIterable {
    case straight
    case curved
    case elbow
}

enum HighlighterCapStyle: String, Codable, CaseIterable {
    case round
    case square
}

enum SliceDirectionMode: String, Codable, CaseIterable {
    case area
    case horizontal
    case vertical
}

enum TextRedactMode: String, Codable, CaseIterable {
    case blur
    case erase
}

enum AnnotationKind: String, Codable {
    case imageOverlay
    case arrow
    case rectangle
    case oval
    case pen
    case highlighter
    case stepCounter
    case text
    case callout
    case keycap
    case magnifier
    case pixelate
    case blur
    case textBlur
    case rulerImprint
    case guideImprint
    case spotlight
}

struct ZappAnnotation: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var kind: AnnotationKind

    // Geometry in canvas pixel coordinates (top-left origin)
    var rect: CGRect = .zero
    var startPoint: CGPoint = .zero
    var endPoint: CGPoint = .zero
    var controlPoint: CGPoint? = nil
    var points: [CGPoint] = []

    // Styling
    var strokeColor: CodableColor = CodableColor(r: 1.0, g: 0.22, b: 0.24, a: 1.0)
    var fillColor: CodableColor = CodableColor(r: 1.0, g: 0.22, b: 0.24, a: 0.0)
    var strokeWidth: CGFloat = 8.0
    var opacity: CGFloat = 1.0
    var cornerRadius: CGFloat = 6.0

    // Rough hand-drawn style
    var isRough: Bool = false
    var roughSeed: UInt32 = 42

    // Arrow options
    var arrowStyle: ArrowStyle = .straight
    var isDoubleHeaded: Bool = false

    // Pen & Highlighter options
    var penSmoothness: Int = 2
    var penVariableWidth: Bool = true
    var highlighterCap: HighlighterCapStyle = .round

    // Step counter
    var stepNumber: Int = 1

    // Text label
    var text: String = "Text"
    var fontSize: CGFloat = 36
    var hasPointerTail: Bool = false
    var tailTarget: CGPoint? = nil

    // Magnifier
    var magnification: CGFloat = 2.0

    // Redaction
    var redactionScale: CGFloat = 14.0
    var textRedactMode: TextRedactMode = .blur
    var textRedactSubRects: [CGRect] = []

    // Spotlight
    var spotlightDimLevel: Int = 6 // 1..9 -> 0.1..0.9

    // Image overlay (PNG data)
    var overlayImageData: Data? = nil

    // Guide
    var isVerticalGuide: Bool = true

    /// Z-ordering rule:
    /// Image overlays sit below vector objects; Spotlight shades always sit on top of everything else.
    var zBucket: Int {
        switch kind {
        case .imageOverlay: return 0
        case .spotlight: return 2
        default: return 1
        }
    }

    var boundingBox: CGRect {
        switch kind {
        case .arrow:
            var pts = [startPoint, endPoint]
            if let c = controlPoint { pts.append(c) }
            let xs = pts.map(\.x)
            let ys = pts.map(\.y)
            return CGRect(
                x: (xs.min() ?? 0) - 16,
                y: (ys.min() ?? 0) - 16,
                width: max(32, (xs.max() ?? 0) - (xs.min() ?? 0) + 32),
                height: max(32, (ys.max() ?? 0) - (ys.min() ?? 0) + 32)
            )
        case .pen, .highlighter:
            guard !points.isEmpty else { return rect }
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            let pad = max(8, strokeWidth)
            return CGRect(
                x: (xs.min() ?? 0) - pad,
                y: (ys.min() ?? 0) - pad,
                width: max(pad * 2, (xs.max() ?? 0) - (xs.min() ?? 0) + pad * 2),
                height: max(pad * 2, (ys.max() ?? 0) - (ys.min() ?? 0) + pad * 2)
            )
        case .rulerImprint:
            let minX = min(startPoint.x, endPoint.x) - 12
            let minY = min(startPoint.y, endPoint.y) - 12
            let maxX = max(startPoint.x, endPoint.x) + 12
            let maxY = max(startPoint.y, endPoint.y) + 12
            return CGRect(x: minX, y: minY, width: max(24, maxX - minX), height: max(24, maxY - minY))
        default:
            return rect
        }
    }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        rect.origin.x += dx
        rect.origin.y += dy
        startPoint.x += dx
        startPoint.y += dy
        endPoint.x += dx
        endPoint.y += dy
        if let c = controlPoint {
            controlPoint = CGPoint(x: c.x + dx, y: c.y + dy)
        }
        if let t = tailTarget {
            tailTarget = CGPoint(x: t.x + dx, y: t.y + dy)
        }
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        textRedactSubRects = textRedactSubRects.map { $0.offsetBy(dx: dx, dy: dy) }
    }

    mutating func rotate90(clockwise: Bool, oldCanvasSize: CGSize) {
        func rot(_ p: CGPoint) -> CGPoint {
            if clockwise {
                return CGPoint(x: oldCanvasSize.height - p.y, y: p.x)
            } else {
                return CGPoint(x: p.y, y: oldCanvasSize.width - p.x)
            }
        }
        func rotRect(_ r: CGRect) -> CGRect {
            let p1 = rot(CGPoint(x: r.minX, y: r.minY))
            let p2 = rot(CGPoint(x: r.maxX, y: r.maxY))
            return CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
        }
        rect = rotRect(rect)
        startPoint = rot(startPoint)
        endPoint = rot(endPoint)
        if let c = controlPoint { controlPoint = rot(c) }
        if let t = tailTarget { tailTarget = rot(t) }
        points = points.map(rot)
        textRedactSubRects = textRedactSubRects.map(rotRect)
        if kind == .guideImprint { isVerticalGuide.toggle() }
    }
}

enum BackdropAspectRatio: String, Codable, CaseIterable, Identifiable {
    case free
    case ratio16x9
    case ratio4x3
    case ratio1x1

    var id: String { rawValue }

    var label: String {
        switch self {
        case .free: return "Auto"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .ratio1x1: return "1:1"
        }
    }

    var numericRatio: CGFloat? {
        switch self {
        case .free: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        }
    }
}

enum ColorVisionMode: String, CaseIterable, Identifiable {
    case normal = "Normal Vision"
    case deuteranopia = "Deuteranopia (Red-Green)"
    case protanopia = "Protanopia (Red-Weak)"
    case tritanopia = "Tritanopia (Blue-Yellow)"
    case grayscale = "Grayscale"

    var id: String { rawValue }
}

struct BackdropConfig: Codable, Equatable {
    var enabled: Bool = false
    var padding: CGFloat = 48
    var cornerRadius: CGFloat = 24
    var shadowRadius: CGFloat = 28
    var shadowOpacity: CGFloat = 0.38
    var gradientStart: CodableColor = CodableColor(hex: "#6366F1")
    var gradientMid: CodableColor = CodableColor(hex: "#8B5CF6")
    var gradientEnd: CodableColor = CodableColor(hex: "#EC4899")
    var gradientAngle: CGFloat = 135
    var aspectRatio: BackdropAspectRatio = .free
    var showWindowChrome: Bool = false
    var windowChromeDark: Bool = true
    var windowChromeTitle: String = ""
    var windowChromeHeight: CGFloat = 64

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        padding = try c.decodeIfPresent(CGFloat.self, forKey: .padding) ?? 48
        cornerRadius = try c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius) ?? 24
        shadowRadius = try c.decodeIfPresent(CGFloat.self, forKey: .shadowRadius) ?? 28
        shadowOpacity = try c.decodeIfPresent(CGFloat.self, forKey: .shadowOpacity) ?? 0.38
        gradientStart = try c.decodeIfPresent(CodableColor.self, forKey: .gradientStart) ?? CodableColor(hex: "#6366F1")
        gradientMid = try c.decodeIfPresent(CodableColor.self, forKey: .gradientMid) ?? CodableColor(hex: "#8B5CF6")
        gradientEnd = try c.decodeIfPresent(CodableColor.self, forKey: .gradientEnd) ?? CodableColor(hex: "#EC4899")
        gradientAngle = try c.decodeIfPresent(CGFloat.self, forKey: .gradientAngle) ?? 135
        aspectRatio = try c.decodeIfPresent(BackdropAspectRatio.self, forKey: .aspectRatio) ?? .free
        showWindowChrome = try c.decodeIfPresent(Bool.self, forKey: .showWindowChrome) ?? false
        windowChromeDark = try c.decodeIfPresent(Bool.self, forKey: .windowChromeDark) ?? true
        windowChromeTitle = try c.decodeIfPresent(String.self, forKey: .windowChromeTitle) ?? ""
        windowChromeHeight = try c.decodeIfPresent(CGFloat.self, forKey: .windowChromeHeight) ?? 64
    }
}

struct ZappDocumentSnapshot: Codable, Identifiable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var sourceAppName: String = "Zapp"
    var baseImagePNG: Data
    var canvasWidth: CGFloat
    var canvasHeight: CGFloat
    var imageOrigin: CGPoint
    var imageSize: CGSize
    var annotations: [ZappAnnotation]
    var backdrop: BackdropConfig
    var sourceFilePath: String?
    var ocrText: String? = nil
}
