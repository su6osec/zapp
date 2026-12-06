import Cocoa
import Carbon.HIToolbox

protocol CanvasViewDelegate: AnyObject {
    func canvasViewDidUpdateInspector(_ canvas: CanvasView, pixelColor: PixelColorInfo?, cursorPos: CGPoint, zoom: CGFloat, selectionRect: CGRect?)
    func canvasViewDidUpdateSelection(_ canvas: CanvasView, selectedAnnotation: ZappAnnotation?, rasterSelection: CGRect?)
    func canvasViewDidChangeDocument(_ canvas: CanvasView)
}

final class CanvasView: NSView {
    weak var delegate: CanvasViewDelegate?

    // Document State
    private(set) var originalUncroppedImage: CGImage
    private(set) var baseImage: CGImage {
        didSet {
            simulatedBaseImage = nil
            baseImageHasTransparentCorners = BackdropRenderer.imageHasTransparentCorners(baseImage)
        }
    }
    private var baseImageHasTransparentCorners: Bool = false
    var colorVisionMode: ColorVisionMode = .normal {
        didSet {
            simulatedBaseImage = nil
            needsDisplay = true
        }
    }
    private var simulatedBaseImage: CGImage?
    private(set) var canvasSize: CGSize
    private(set) var imageOrigin: CGPoint = .zero
    private(set) var imageSize: CGSize
    private(set) var annotations: [ZappAnnotation] = []
    var backdrop: BackdropConfig = BackdropConfig() {
        didSet {
            if zoomScale <= fitScaleForWindow() + 0.02 {
                zoomFitWindow()
            } else {
                needsDisplay = true
            }
            delegate?.canvasViewDidChangeDocument(self)
        }
    }

    private var cachedBuffer: BitmapBuffer?

    // Tool & Style State (nothing selected by default until user picks a tool)
    var currentTool: EditorTool? = nil {
        didSet {
            finishInlineTextEditing()
            rulerPreview = nil
            if currentTool == .pixelate { redactUseBlur = false }
            else if currentTool == .blur { redactUseBlur = true }
            if oldValue != currentTool && currentTool != .select {
                selectedAnnotationID = nil
                rasterSelection = nil
                contrastReport = nil
            } else if currentTool == nil {
                selectedAnnotationID = nil
                rasterSelection = nil
                contrastReport = nil
            }
            if oldValue != currentTool && currentTool != .sliceCutout {
                sliceStripRect = nil
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: rasterSelection)
        }
    }
    var strokeColor: NSColor = NSColor(srgbRed: 1.0, green: 0.22, blue: 0.24, alpha: 1.0)
    var fillOpacity: CGFloat = 0.0
    var strokeWidth: CGFloat = 8.0
    var fontSize: CGFloat = 36.0
    var isRoughStyle: Bool = false
    var arrowStyle: ArrowStyle = .straight
    var arrowDoubleHeaded: Bool = false
    var textPillEnabled: Bool = false
    var textHasPointerTail: Bool = false
    var textRedactMode: TextRedactMode = .blur
    var stepCounterNext: Int = 1
    var spotlightDimLevel: Int = 6
    var redactionScale: CGFloat = 14.0
    var redactUseBlur: Bool = false
    var magnifierZoom: CGFloat = 2.2
    var penVariableWidth: Bool = true
    var penSmoothness: Int = 2
    var highlighterCap: HighlighterCapStyle = .round
    var sliceDirection: SliceDirectionMode = .area {
        didSet {
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: rasterSelection)
        }
    }
    var sliceSeamlessJoin: Bool = true {
        didSet { needsDisplay = true }
    }

    var selectedAnnotation: ZappAnnotation? {
        selectedAnnotationID.flatMap { id in annotations.first(where: { $0.id == id }) }
    }
    var canUndoDocument: Bool { undoManager?.canUndo ?? false }
    var canRedoDocument: Bool { undoManager?.canRedo ?? false }
    var undoActionTitle: String { undoManager?.undoActionName ?? "" }
    var redoActionTitle: String { undoManager?.redoActionName ?? "" }
    var hasAnnotations: Bool { !annotations.isEmpty }
    var hasAnyDocumentChanges: Bool {
        canUndoDocument || canRedoDocument || !annotations.isEmpty ||
        backdrop.enabled || backdrop.showWindowChrome ||
        baseImage.width != originalUncroppedImage.width ||
        baseImage.height != originalUncroppedImage.height
    }

    static func contrastPillColor(for textColor: NSColor) -> CodableColor {
        let srgb = textColor.usingColorSpace(.sRGB) ?? textColor
        let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return luminance < 0.35
            ? CodableColor(r: 0.97, g: 0.98, b: 1.0, a: 0.94)
            : CodableColor(r: 0.08, g: 0.09, b: 0.12, a: 0.90)
    }

    // Viewport & Zoom
    private(set) var zoomScale: CGFloat = 1.0
    private(set) var panOffset: CGPoint = .zero

    // Selection & Interaction
    private(set) var selectedAnnotationID: UUID?
    private(set) var rasterSelection: CGRect?
    private var copiedAnnotation: ZappAnnotation?
    private var copiedAnnotationPasteboardChangeCount: Int = -1

    private var draftAnnotation: ZappAnnotation?
    private var dragMode: DragMode = .none
    private var dragStartDocPt: CGPoint = .zero
    private var dragLastDocPt: CGPoint = .zero
    private var dragInitialAnnotation: ZappAnnotation?
    private var dragInitialRect: CGRect = .zero

    // Rubber-band Z+Drag zoom & key holds
    private var isZKeyDown = false
    private var isSpaceKeyDown = false
    private var isOptSGuideHeld = false
    private var isOptDGuideHeld = false
    private var zRubberBandRect: CGRect?
    private var sliceStripRect: CGRect?
    var hasActiveSliceSelection: Bool { sliceStripRect != nil }
    var activeSliceRect: CGRect? { sliceStripRect }

    // Ruler & Guides
    private var cursorDocPt: CGPoint = .zero
    private var rulerPreview: RulerMeasurement?
    private var rulerOuterBounds = false
    private var rulerSensitivity: Double = 18.0
    private var guidePreview: (isVertical: Bool, pos: CGFloat)?

    // Contrast Badge
    private var contrastReport: ContrastReport?
    private var contrastBadgeRect: CGRect = .zero
    private var showAPCAInsteadOfWCAG = false

    // Inline Text Editor
    private var activeTextEditor: NSTextView?
    private var editingTextAnnotationID: UUID?

    private var trackingArea: NSTrackingArea?

    private enum DragMode {
        case none
        case drawAnnotation
        case moveAnnotation
        case resizeHandle(Int)
        case moveControlPoint
        case moveTailTarget
        case drawRasterSelection
        case moveRasterSelection
        case drawSliceCutout
        case moveSliceSelection
        case resizeSliceHandle(Int)
        case rubberBandZoom
        case panCanvas
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(cgImage: CGImage, snapshot: ZappDocumentSnapshot? = nil) {
        self.originalUncroppedImage = cgImage
        self.baseImage = cgImage
        self.baseImageHasTransparentCorners = BackdropRenderer.imageHasTransparentCorners(cgImage)
        let sz = CGSize(width: cgImage.width, height: cgImage.height)
        self.imageSize = sz
        self.canvasSize = sz

        if let snap = snapshot {
            self.canvasSize = CGSize(width: snap.canvasWidth, height: snap.canvasHeight)
            self.imageOrigin = snap.imageOrigin
            self.imageSize = snap.imageSize
            self.annotations = snap.annotations
            self.backdrop = snap.backdrop
            let maxStep = snap.annotations.filter { $0.kind == .stepCounter }.map(\.stepNumber).max() ?? 0
            self.stepCounterNext = maxStep + 1
        } else {
            self.backdrop.cornerRadius = AppSettings.shared.screenshotCornerRadius
            self.backdrop.shadowRadius = AppSettings.shared.screenshotShadowRadius
        }

        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        self.cachedBuffer = BitmapBuffer(cgImage: baseImage)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        discardCursorRects()
        let cursor: NSCursor
        switch currentTool {
        case nil:
            cursor = .arrow
        case .text, .callout, .keycap:
            cursor = .iBeam
        default:
            cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: - Snapshot & Undo

    func performUndo() {
        finishInlineTextEditing()
        undoManager?.undo()
    }

    func performRedo() {
        finishInlineTextEditing()
        undoManager?.redo()
    }

    func applyBackdrop(_ newBackdrop: BackdropConfig, undoActionName: String? = nil) {
        if let actionName = undoActionName, newBackdrop != backdrop {
            let prev = captureUndoState()
            backdrop = newBackdrop
            registerUndo(actionName: actionName, previousState: prev)
        } else {
            backdrop = newBackdrop
        }
    }

    func makeSnapshot(id: UUID = UUID(), sourceAppName: String, sourceFileURL: URL?) -> ZappDocumentSnapshot? {
        let rep = NSBitmapImageRep(cgImage: baseImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return ZappDocumentSnapshot(
            id: id,
            createdAt: Date(),
            sourceAppName: sourceAppName,
            baseImagePNG: png,
            canvasWidth: canvasSize.width,
            canvasHeight: canvasSize.height,
            imageOrigin: imageOrigin,
            imageSize: imageSize,
            annotations: annotations,
            backdrop: backdrop,
            sourceFilePath: sourceFileURL?.path
        )
    }

    private struct UndoState {
        let baseImage: CGImage
        let canvasSize: CGSize
        let imageOrigin: CGPoint
        let imageSize: CGSize
        let annotations: [ZappAnnotation]
        let backdrop: BackdropConfig
    }

    private func captureUndoState() -> UndoState {
        UndoState(
            baseImage: baseImage,
            canvasSize: canvasSize,
            imageOrigin: imageOrigin,
            imageSize: imageSize,
            annotations: annotations,
            backdrop: backdrop
        )
    }

    private func registerUndo(actionName: String, previousState: UndoState) {
        undoManager?.registerUndo(withTarget: self) { target in
            let redoState = target.captureUndoState()
            target.restoreState(previousState)
            target.registerUndo(actionName: actionName, previousState: redoState)
        }
        undoManager?.setActionName(actionName)
        delegate?.canvasViewDidChangeDocument(self)
    }

    private func restoreState(_ state: UndoState) {
        baseImage = state.baseImage
        canvasSize = state.canvasSize
        imageOrigin = state.imageOrigin
        imageSize = state.imageSize
        annotations = state.annotations
        backdrop = state.backdrop
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        selectedAnnotationID = nil
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
        delegate?.canvasViewDidChangeDocument(self)
    }

    // MARK: - Coordinate Conversion

    private func docToView(_ pt: CGPoint) -> CGPoint {
        let origin = effectiveContentOrigin()
        return CGPoint(
            x: origin.x + pt.x * zoomScale,
            y: origin.y + pt.y * zoomScale
        )
    }

    private func viewToDoc(_ pt: CGPoint) -> CGPoint {
        let origin = effectiveContentOrigin()
        return CGPoint(
            x: (pt.x - origin.x) / zoomScale,
            y: (pt.y - origin.y) / zoomScale
        )
    }

    private func effectiveContentOrigin() -> CGPoint {
        let chromeH: CGFloat = backdrop.showWindowChrome ? max(36, backdrop.windowChromeHeight) : 0
        let padOffset = backdrop.enabled ? backdrop.padding * zoomScale : 0
        let totalW = canvasSize.width * zoomScale + padOffset * 2
        let totalH = (canvasSize.height + chromeH) * zoomScale + padOffset * 2
        let cx = (bounds.width - totalW) / 2 + panOffset.x + padOffset
        let cy = (bounds.height - totalH) / 2 + panOffset.y + padOffset + chromeH * zoomScale
        return CGPoint(x: cx, y: cy)
    }

    private func fitScaleForWindow() -> CGFloat {
        let chromeH: CGFloat = backdrop.showWindowChrome ? max(36, backdrop.windowChromeHeight) : 0
        let shadowPad: CGFloat = (!backdrop.enabled && backdrop.shadowRadius > 0) ? backdrop.shadowRadius * 1.45 : 0
        let pad = backdrop.enabled ? backdrop.padding * 2 : shadowPad
        let availW = max(120, bounds.width - 76)
        let availH = max(120, bounds.height - 64)
        let sx = availW / max(1, canvasSize.width + pad)
        let sy = availH / max(1, canvasSize.height + chromeH + pad)
        return max(0.05, min(8.0, min(sx, sy)))
    }

    func applyQuickBackdropPreset(index: Int?) {
        var next = backdrop
        if let index, index >= 0, index < BackdropRenderer.presets.count {
            let p = BackdropRenderer.presets[index]
            next.enabled = true
            next.gradientStart = CodableColor(hex: p.start)
            next.gradientMid = CodableColor(hex: p.mid)
            next.gradientEnd = CodableColor(hex: p.end)
            applyBackdrop(next, undoActionName: "Apply Backdrop")
        } else {
            next.enabled = false
            applyBackdrop(next, undoActionName: "Remove Backdrop")
        }
    }

    private func clampPanOffset() {
        let chromeH: CGFloat = backdrop.showWindowChrome ? max(36, backdrop.windowChromeHeight) : 0
        let pad = backdrop.enabled ? backdrop.padding * 2 : 0
        let contentW = (canvasSize.width + pad) * zoomScale
        let contentH = (canvasSize.height + chromeH + pad) * zoomScale
        if contentW <= bounds.width && contentH <= bounds.height {
            panOffset = .zero
            return
        }
        let maxPanX = max(0, (contentW - bounds.width) / 2 + 40)
        let maxPanY = max(0, (contentH - bounds.height) / 2 + 40)
        panOffset.x = max(-maxPanX, min(maxPanX, panOffset.x))
        panOffset.y = max(-maxPanY, min(maxPanY, panOffset.y))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let wasFit = abs(zoomScale - fitScaleForWindow()) < 0.02
        super.setFrameSize(newSize)
        if wasFit && newSize.width > 50 && newSize.height > 50 {
            zoomFitWindow()
        } else {
            clampPanOffset()
        }
    }

    // MARK: - Zoom Navigation

    func zoomFitWindow() {
        zoomScale = fitScaleForWindow()
        panOffset = .zero
        needsDisplay = true
        notifyInspector()
    }

    func zoom100Percent() {
        zoomScale = 1.0
        panOffset = .zero
        clampPanOffset()
        needsDisplay = true
        notifyInspector()
    }

    func zoomStep(factor: CGFloat) {
        zoomScale = max(0.05, min(24.0, zoomScale * factor))
        clampPanOffset()
        needsDisplay = true
        notifyInspector()
    }

    func zoomToRect(_ docRect: CGRect) {
        guard docRect.width > 4, docRect.height > 4 else { return }
        let availW = max(100, bounds.width - 60)
        let availH = max(100, bounds.height - 60)
        zoomScale = max(0.1, min(24.0, min(availW / docRect.width, availH / docRect.height)))
        let totalW = canvasSize.width * zoomScale
        let totalH = canvasSize.height * zoomScale
        let baseX = (bounds.width - totalW) / 2
        let baseY = (bounds.height - totalH) / 2
        let targetScreenX = bounds.width / 2 - docRect.midX * zoomScale
        let targetScreenY = bounds.height / 2 - docRect.midY * zoomScale
        panOffset = CGPoint(x: targetScreenX - baseX, y: targetScreenY - baseY)
        needsDisplay = true
        notifyInspector()
    }

    func zoomToSelectionFit() {
        if let sel = activeFocusRect() {
            zoomToRect(sel.insetBy(dx: -20, dy: -20))
        } else {
            zoomFitWindow()
        }
    }

    func zoomToSelectionTopLeft() {
        let sel = activeFocusRect() ?? CGRect(origin: .zero, size: canvasSize)
        let cornerRect = CGRect(x: sel.minX - 40, y: sel.minY - 40, width: 280, height: 220)
        zoomToRect(cornerRect)
    }

    func zoomToSelectionBottomRight() {
        let sel = activeFocusRect() ?? CGRect(origin: .zero, size: canvasSize)
        let cornerRect = CGRect(x: sel.maxX - 240, y: sel.maxY - 180, width: 280, height: 220)
        zoomToRect(cornerRect)
    }

    private func activeFocusRect() -> CGRect? {
        if let r = rasterSelection ?? sliceStripRect { return r }
        if let id = selectedAnnotationID, let ann = annotations.first(where: { $0.id == id }) {
            return ann.boundingBox
        }
        return nil
    }

    // MARK: - Document Operations

    func compositeFinalImage() -> CGImage? {
        BackdropRenderer.compositeDocument(
            baseImage: baseImage,
            canvasSize: canvasSize,
            imageOrigin: imageOrigin,
            imageSize: imageSize,
            annotations: annotations,
            backdrop: backdrop
        )
    }

    func compositeRasterSelectionImage() -> CGImage? {
        guard let sel = rasterSelection, sel.width >= 2, sel.height >= 2 else { return nil }
        return BackdropRenderer.compositeDocument(
            baseImage: baseImage,
            canvasSize: canvasSize,
            imageOrigin: imageOrigin,
            imageSize: imageSize,
            annotations: annotations,
            backdrop: BackdropConfig(),
            cropRect: sel
        )
    }

    func autoTrimWhitespace() {
        guard let trimmed = BackdropRenderer.autoTrimWhitespace(in: baseImage) else {
            ToastHUD.shared.show(message: "Already Tightly Trimmed", symbol: "crop")
            return
        }
        let prev = captureUndoState()
        baseImage = trimmed
        canvasSize = CGSize(width: trimmed.width, height: trimmed.height)
        imageOrigin = .zero
        imageSize = canvasSize
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        registerUndo(actionName: "Auto-Trim Whitespace", previousState: prev)
        zoomFitWindow()
        ToastHUD.shared.show(message: "Whitespace Trimmed", symbol: "crop")
    }

    func slicePreviewHighlightRect(for strip: CGRect) -> CGRect {
        switch sliceDirection {
        case .area:
            return strip
        case .horizontal:
            return CGRect(x: 0, y: strip.minY, width: canvasSize.width, height: strip.height)
        case .vertical:
            return CGRect(x: strip.minX, y: 0, width: strip.width, height: canvasSize.height)
        }
    }

    func clearSliceSelection() {
        sliceStripRect = nil
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: rasterSelection)
    }

    func commitSliceCutout() {
        guard let strip = sliceStripRect else { return }
        applySliceCutout(stripRect: strip)
    }

    func applySliceCutout(stripRect: CGRect) {
        let localRect = stripRect.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)
        if sliceDirection == .area {
            guard localRect.width >= 4, localRect.height >= 4,
                  let cutImg = BackdropRenderer.cutArea(in: baseImage, rect: localRect) else { return }
            let prev = captureUndoState()
            baseImage = cutImg
            cachedBuffer = BitmapBuffer(cgImage: baseImage)
            annotations = annotations.filter { ann in
                let box = ann.boundingBox
                return !(box.minX >= stripRect.minX && box.maxX <= stripRect.maxX &&
                         box.minY >= stripRect.minY && box.maxY <= stripRect.maxY)
            }
            sliceStripRect = nil
            rasterSelection = nil
            registerUndo(actionName: "Cut Area", previousState: prev)
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: nil)
            ToastHUD.shared.show(message: "Area Cut Out", symbol: "scissors")
            return
        }

        let isHorizontalStrip = (sliceDirection == .horizontal)
        guard let sliced = BackdropRenderer.sliceCutout(
            in: baseImage,
            stripRect: localRect,
            isHorizontalStrip: isHorizontalStrip,
            seamlessJoin: sliceSeamlessJoin
        ) else { return }
        let prev = captureUndoState()
        let oldSize = CGSize(width: baseImage.width, height: baseImage.height)
        baseImage = sliced
        canvasSize = CGSize(width: sliced.width, height: sliced.height)
        imageOrigin = .zero
        imageSize = canvasSize
        cachedBuffer = BitmapBuffer(cgImage: baseImage)

        if isHorizontalStrip {
            let deltaH = CGFloat(sliced.height) - oldSize.height
            let cutMinY = localRect.minY
            let cutMaxY = localRect.maxY
            annotations = annotations.compactMap {
                var copy = $0
                let box = copy.boundingBox
                if box.minY >= cutMinY && box.maxY <= cutMaxY { return nil }
                if box.midY > cutMaxY || box.midY > localRect.midY {
                    copy.translate(dx: 0, dy: deltaH)
                }
                return copy
            }
        } else {
            let deltaW = CGFloat(sliced.width) - oldSize.width
            let cutMinX = localRect.minX
            let cutMaxX = localRect.maxX
            annotations = annotations.compactMap {
                var copy = $0
                let box = copy.boundingBox
                if box.minX >= cutMinX && box.maxX <= cutMaxX { return nil }
                if box.midX > cutMaxX || box.midX > localRect.midX {
                    copy.translate(dx: deltaW, dy: 0)
                }
                return copy
            }
        }
        sliceStripRect = nil
        rasterSelection = nil
        registerUndo(actionName: "Slice Cutout", previousState: prev)
        zoomFitWindow()
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: nil)
        ToastHUD.shared.show(message: "Section Sliced Out", symbol: "scissors")
    }

    func applyCropToSelection() {
        guard let sel = rasterSelection, sel.width >= 4, sel.height >= 4 else { return }
        let prev = captureUndoState()
        guard let cropped = BackdropRenderer.compositeDocument(
            baseImage: baseImage,
            canvasSize: canvasSize,
            imageOrigin: imageOrigin,
            imageSize: imageSize,
            annotations: [],
            backdrop: BackdropConfig(),
            cropRect: sel
        ) else { return }

        baseImage = cropped
        canvasSize = CGSize(width: cropped.width, height: cropped.height)
        imageOrigin = .zero
        imageSize = canvasSize
        annotations = annotations.map {
            var copy = $0
            copy.translate(dx: -sel.minX, dy: -sel.minY)
            return copy
        }
        rasterSelection = nil
        contrastReport = nil
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        registerUndo(actionName: "Crop", previousState: prev)
        zoomFitWindow()
    }

    func resetCrop() {
        let prev = captureUndoState()
        baseImage = originalUncroppedImage
        canvasSize = CGSize(width: baseImage.width, height: baseImage.height)
        imageOrigin = .zero
        imageSize = canvasSize
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        rasterSelection = nil
        registerUndo(actionName: "Reset Crop", previousState: prev)
        zoomFitWindow()
    }

    /// Reverts all annotations, crops, rotations, slices, and backdrop/chrome edits back to the original capture.
    func resetToOriginalAll() {
        finishInlineTextEditing()
        guard hasAnyDocumentChanges else { return }
        let prev = captureUndoState()
        baseImage = originalUncroppedImage
        canvasSize = CGSize(width: baseImage.width, height: baseImage.height)
        imageOrigin = .zero
        imageSize = canvasSize
        annotations.removeAll()
        selectedAnnotationID = nil
        rasterSelection = nil
        sliceStripRect = nil
        contrastReport = nil
        stepCounterNext = 1
        var freshBackdrop = BackdropConfig()
        freshBackdrop.cornerRadius = AppSettings.shared.screenshotCornerRadius
        freshBackdrop.shadowRadius = AppSettings.shared.screenshotShadowRadius
        backdrop = freshBackdrop
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        registerUndo(actionName: "Undo All", previousState: prev)
        zoomFitWindow()
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: nil)
        ToastHUD.shared.show(message: "Reverted All Changes", symbol: "arrow.counterclockwise")
    }

    func flipImage(horizontal: Bool) {
        let prev = captureUndoState()
        let w = baseImage.width
        let h = baseImage.height
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        if horizontal {
            ctx.translateBy(x: CGFloat(w), y: 0)
            ctx.scaleBy(x: -1, y: 1)
        } else {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
        }
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let flipped = ctx.makeImage() else { return }
        baseImage = flipped
        cachedBuffer = BitmapBuffer(cgImage: flipped)
        registerUndo(actionName: horizontal ? "Flip Horizontal" : "Flip Vertical", previousState: prev)
        needsDisplay = true
    }

    func addPaddingAroundSelection(_ pad: CGFloat = 16) {
        if let sel = rasterSelection {
            rasterSelection = sel.insetBy(dx: -pad, dy: -pad).intersection(CGRect(origin: .zero, size: canvasSize))
            updateContrastForSelection()
            needsDisplay = true
        } else {
            let prev = captureUndoState()
            expandCanvasToInclude(CGRect(x: -pad, y: -pad, width: canvasSize.width + pad * 2, height: canvasSize.height + pad * 2))
            registerUndo(actionName: "Add Padding", previousState: prev)
        }
    }

    func rotate90(clockwise: Bool) {
        let prev = captureUndoState()
        let oldW = baseImage.width
        let oldH = baseImage.height
        let newW = oldH
        let newH = oldW
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: newW, height: newH, bitsPerComponent: 8, bytesPerRow: newW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }

        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(newH))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(newW), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: oldW, height: oldH))
        guard let rotatedCG = ctx.makeImage() else { return }

        let oldCanvas = canvasSize
        baseImage = rotatedCG
        canvasSize = CGSize(width: oldCanvas.height, height: oldCanvas.width)
        imageOrigin = .zero
        imageSize = CGSize(width: rotatedCG.width, height: rotatedCG.height)
        annotations = annotations.map {
            var copy = $0
            copy.rotate90(clockwise: clockwise, oldCanvasSize: oldCanvas)
            return copy
        }
        rasterSelection = nil
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        registerUndo(actionName: clockwise ? "Rotate Right" : "Rotate Left", previousState: prev)
        zoomFitWindow()
    }

    func resizeImage(to newSize: CGSize) {
        let w = max(2, min(12000, Int(newSize.width)))
        let h = max(2, min(12000, Int(newSize.height)))
        let prev = captureUndoState()
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let resized = ctx.makeImage() else { return }

        let scaleX = CGFloat(w) / max(1, imageSize.width)
        let scaleY = CGFloat(h) / max(1, imageSize.height)
        baseImage = resized
        imageSize = CGSize(width: w, height: h)
        canvasSize = imageSize
        imageOrigin = .zero
        annotations = annotations.map { ann in
            var c = ann
            c.rect = CGRect(x: c.rect.minX * scaleX, y: c.rect.minY * scaleY, width: c.rect.width * scaleX, height: c.rect.height * scaleY)
            c.startPoint = CGPoint(x: c.startPoint.x * scaleX, y: c.startPoint.y * scaleY)
            c.endPoint = CGPoint(x: c.endPoint.x * scaleX, y: c.endPoint.y * scaleY)
            if let cp = c.controlPoint { c.controlPoint = CGPoint(x: cp.x * scaleX, y: cp.y * scaleY) }
            c.points = c.points.map { CGPoint(x: $0.x * scaleX, y: $0.y * scaleY) }
            return c
        }
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        registerUndo(actionName: "Resize", previousState: prev)
        zoomFitWindow()
    }

    func rasterizeAnnotations() {
        let prev = captureUndoState()
        guard let flattened = BackdropRenderer.compositeDocument(
            baseImage: baseImage,
            canvasSize: canvasSize,
            imageOrigin: imageOrigin,
            imageSize: imageSize,
            annotations: annotations,
            backdrop: BackdropConfig()
        ) else { return }
        baseImage = flattened
        canvasSize = CGSize(width: flattened.width, height: flattened.height)
        imageOrigin = .zero
        imageSize = canvasSize
        annotations.removeAll()
        selectedAnnotationID = nil
        cachedBuffer = BitmapBuffer(cgImage: baseImage)
        registerUndo(actionName: "Rasterize", previousState: prev)
        needsDisplay = true
    }

    func appendOverlayImage(_ cgImage: CGImage) {
        let normalized = ExportManager.normalizedSRGBImage(from: cgImage)
        let rep = NSBitmapImageRep(cgImage: normalized)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let prev = captureUndoState()
        let w = CGFloat(normalized.width)
        let h = CGFloat(normalized.height)
        let rect = CGRect(x: (canvasSize.width - w) / 2, y: (canvasSize.height - h) / 2, width: w, height: h)
        let ann = ZappAnnotation(
            kind: .imageOverlay,
            rect: rect,
            opacity: 1.0,
            overlayImageData: png
        )
        annotations.append(ann)
        selectedAnnotationID = ann.id
        expandCanvasToInclude(rect)
        registerUndo(actionName: "Add Overlay", previousState: prev)
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: ann, rasterSelection: nil)
    }

    func replaceBaseImageWithSubjectLift(_ liftedCG: CGImage) {
        let prev = captureUndoState()
        baseImage = liftedCG
        cachedBuffer = BitmapBuffer(cgImage: liftedCG)
        registerUndo(actionName: "Lift Subject", previousState: prev)
        needsDisplay = true
    }

    func addAutoRedactPixelations(pixelRects: [CGRect]) {
        guard !pixelRects.isEmpty else { return }
        let prev = captureUndoState()
        for pr in pixelRects {
            let docRect = pr.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
            let ann = ZappAnnotation(kind: .pixelate, rect: docRect, redactionScale: 14)
            annotations.append(ann)
        }
        registerUndo(actionName: "Auto-Redact Secrets", previousState: prev)
        needsDisplay = true
    }

    func duplicateSelectedAnnotation() {
        guard let id = selectedAnnotationID,
              var copy = annotations.first(where: { $0.id == id }) else { return }
        let prev = captureUndoState()
        copy.id = UUID()
        copy.translate(dx: 24, dy: 24)
        annotations.append(copy)
        selectedAnnotationID = copy.id
        expandCanvasToInclude(copy.boundingBox)
        registerUndo(actionName: "Duplicate", previousState: prev)
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: copy, rasterSelection: nil)
    }

    @objc func copy(_ sender: Any?) {
        (window?.windowController as? EditorWindowController)?.copyAction()
    }

    @objc func paste(_ sender: Any?) {
        pasteFromClipboardOrCopied()
    }

    func copySelectedOrImage() -> Bool {
        if rasterSelection != nil, let crop = compositeRasterSelectionImage() {
            ExportManager.copyToClipboard(cgImage: crop)
            ToastHUD.shared.show(message: "Selection Copied")
            return true
        }
        if (currentTool == .select || currentTool == nil),
           let id = selectedAnnotationID,
           let ann = annotations.first(where: { $0.id == id }) {
            copiedAnnotation = ann
            // Also export a rendered bitmap of the selected object/overlay to the system clipboard so external paste is never empty/blank
            if ann.kind == .imageOverlay,
               let data = ann.overlayImageData,
               let cg = ExportManager.decodeCGImage(fromData: data) {
                ExportManager.copyToClipboard(cgImage: cg)
            } else if let cropped = BackdropRenderer.compositeDocument(
                baseImage: baseImage,
                canvasSize: canvasSize,
                imageOrigin: imageOrigin,
                imageSize: imageSize,
                annotations: annotations,
                backdrop: BackdropConfig(),
                cropRect: ann.boundingBox.insetBy(dx: -8, dy: -8)
            ) {
                ExportManager.copyToClipboard(cgImage: cropped)
            }
            copiedAnnotationPasteboardChangeCount = NSPasteboard.general.changeCount
            ToastHUD.shared.show(message: "Object Copied")
            return true
        }
        return false
    }

    func pasteFromClipboardOrCopied() {
        let pb = NSPasteboard.general
        if var copy = copiedAnnotation, pb.changeCount == copiedAnnotationPasteboardChangeCount {
            let prev = captureUndoState()
            copy.id = UUID()
            copy.translate(dx: 28, dy: 28)
            annotations.append(copy)
            selectedAnnotationID = copy.id
            registerUndo(actionName: "Paste Object", previousState: prev)
            needsDisplay = true
            return
        }
        if let cg = ExportManager.imageFromClipboard() {
            appendOverlayImage(cg)
            return
        }
        if var copy = copiedAnnotation {
            let prev = captureUndoState()
            copy.id = UUID()
            copy.translate(dx: 28, dy: 28)
            annotations.append(copy)
            selectedAnnotationID = copy.id
            registerUndo(actionName: "Paste Object", previousState: prev)
            needsDisplay = true
        }
    }

    func deleteSelectionOrObject() {
        if let id = selectedAnnotationID {
            let prev = captureUndoState()
            annotations.removeAll { $0.id == id }
            selectedAnnotationID = nil
            registerUndo(actionName: "Delete Annotation", previousState: prev)
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
            return
        }

        if let sel = rasterSelection {
            let imgSpace = sel.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)
                .intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))
            guard imgSpace.width >= 2, imgSpace.height >= 2 else { return }
            let prev = captureUndoState()
            if let filled = InpaintingEngine.removeObject(in: baseImage, pixelRect: imgSpace) {
                baseImage = filled
                cachedBuffer = BitmapBuffer(cgImage: baseImage)
                rasterSelection = nil
                contrastReport = nil
                registerUndo(actionName: "Object Removal", previousState: prev)
                needsDisplay = true
            }
        }
    }

    func updateSelectedAnnotation(_ transform: (inout ZappAnnotation) -> Void) {
        guard let id = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        let prev = captureUndoState()
        transform(&annotations[idx])
        registerUndo(actionName: "Edit Style", previousState: prev)
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: annotations[idx], rasterSelection: rasterSelection)
    }

    func resetStepCounter() {
        stepCounterNext = 1
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: rasterSelection)
        ToastHUD.shared.show(message: "Step Counter Reset", symbol: "1.circle.fill")
    }

    func clearAllAnnotations() {
        guard !annotations.isEmpty else { return }
        let prev = captureUndoState()
        annotations.removeAll()
        selectedAnnotationID = nil
        stepCounterNext = 1
        registerUndo(actionName: "Clear Annotations", previousState: prev)
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
        ToastHUD.shared.show(message: "Annotations Cleared", symbol: "trash")
    }

    func applyRedactToSelection(useBlur: Bool) {
        guard let sel = rasterSelection, sel.width >= 4, sel.height >= 4 else { return }
        let prev = captureUndoState()
        let ann = ZappAnnotation(
            kind: useBlur ? .blur : .pixelate,
            rect: sel,
            redactionScale: max(6, redactionScale)
        )
        annotations.append(ann)
        selectedAnnotationID = ann.id
        rasterSelection = nil
        contrastReport = nil
        registerUndo(actionName: useBlur ? "Blur Selection" : "Pixelate Selection", previousState: prev)
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: ann, rasterSelection: nil)
    }

    func eraseRasterSelectionObject() {
        guard rasterSelection != nil else { return }
        deleteSelectionOrObject()
    }

    func clearRasterSelection() {
        rasterSelection = nil
        contrastReport = nil
        needsDisplay = true
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: selectedAnnotation, rasterSelection: nil)
    }

    private func expandCanvasToInclude(_ rect: CGRect) {
        let minLimit: CGFloat = -6000
        let maxLimit: CGFloat = 6000
        var shiftX: CGFloat = 0
        var shiftY: CGFloat = 0

        if rect.minX < 0 {
            shiftX = min(6000, -rect.minX)
        }
        if rect.minY < 0 {
            shiftY = min(6000, -rect.minY)
        }

        if shiftX > 0 || shiftY > 0 {
            imageOrigin.x += shiftX
            imageOrigin.y += shiftY
            canvasSize.width = min(maxLimit - minLimit, canvasSize.width + shiftX)
            canvasSize.height = min(maxLimit - minLimit, canvasSize.height + shiftY)
            for i in annotations.indices {
                annotations[i].translate(dx: shiftX, dy: shiftY)
            }
            if var r = rasterSelection {
                r.origin.x += shiftX
                r.origin.y += shiftY
                rasterSelection = r
            }
        }

        let newMaxX = max(canvasSize.width, rect.maxX + shiftX)
        let newMaxY = max(canvasSize.height, rect.maxY + shiftY)
        canvasSize.width = min(12000, newMaxX)
        canvasSize.height = min(12000, newMaxY)
    }

    // MARK: - Mouse Interaction

    override func mouseMoved(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        cursorDocPt = viewToDoc(viewPt)
        updateGuidePreview(flags: event.modifierFlags)
        if currentTool == .ruler {
            updateRulerAtCursor(outer: event.modifierFlags.contains(.shift))
        }
        notifyInspector()
        if guidePreview != nil || rulerPreview != nil {
            needsDisplay = true
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if currentTool == .ruler || rulerPreview != nil {
            rulerSensitivity = max(4.0, min(80.0, rulerSensitivity + Double(event.scrollingDeltaY) * 0.5))
            updateRulerAtCursor(outer: event.modifierFlags.contains(.shift))
            needsDisplay = true
            return
        }
        if event.modifierFlags.contains(.command) {
            let factor = 1.0 + event.scrollingDeltaY * 0.015
            zoomStep(factor: max(0.8, min(1.25, factor)))
            return
        }
        // Only pan when zoomed larger than viewport; keep image centered otherwise
        let pad = backdrop.enabled ? backdrop.padding * 2 : 0
        let contentW = (canvasSize.width + pad) * zoomScale
        let contentH = (canvasSize.height + pad) * zoomScale
        if contentW > bounds.width || contentH > bounds.height {
            panOffset.x += event.scrollingDeltaX
            panOffset.y -= event.scrollingDeltaY
            clampPanOffset()
            needsDisplay = true
        } else if panOffset != .zero {
            panOffset = .zero
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        zoomStep(factor: 1.0 + event.magnification)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishInlineTextEditing()

        let viewPt = convert(event.locationInWindow, from: nil)
        let docPt = viewToDoc(viewPt)
        cursorDocPt = docPt

        // Opt+Click on contrast badge toggles WCAG / APCA
        if event.modifierFlags.contains(.option), !contrastBadgeRect.isEmpty, contrastBadgeRect.contains(viewPt) {
            showAPCAInsteadOfWCAG.toggle()
            needsDisplay = true
            return
        }

        // Imprint alignment guide if previewing
        if let guide = guidePreview {
            let prev = captureUndoState()
            let ann = ZappAnnotation(
                kind: .guideImprint,
                startPoint: CGPoint(x: guide.pos, y: guide.pos),
                strokeColor: CodableColor(nsColor: .systemCyan),
                isVerticalGuide: guide.isVertical
            )
            annotations.append(ann)
            registerUndo(actionName: "Imprint Guide", previousState: prev)
            needsDisplay = true
            return
        }

        // Imprint ruler if active
        if let ruler = rulerPreview {
            let prev = captureUndoState()
            let hSpan = ruler.horizontalSpan
            let vSpan = ruler.verticalSpan
            let useH = hSpan >= vSpan
            let start = useH
                ? CGPoint(x: ruler.leftX + imageOrigin.x, y: ruler.origin.y + imageOrigin.y)
                : CGPoint(x: ruler.origin.x + imageOrigin.x, y: ruler.topY + imageOrigin.y)
            let end = useH
                ? CGPoint(x: ruler.rightX + imageOrigin.x, y: ruler.origin.y + imageOrigin.y)
                : CGPoint(x: ruler.origin.x + imageOrigin.x, y: ruler.bottomY + imageOrigin.y)
            let ann = ZappAnnotation(
                kind: .rulerImprint,
                startPoint: start,
                endPoint: end,
                strokeColor: CodableColor(nsColor: strokeColor)
            )
            annotations.append(ann)
            selectedAnnotationID = ann.id
            rulerPreview = nil
            registerUndo(actionName: "Imprint Ruler", previousState: prev)
            needsDisplay = true
            return
        }

        // Z + Drag rubber-band zoom
        if isZKeyDown {
            dragMode = .rubberBandZoom
            dragStartDocPt = docPt
            zRubberBandRect = CGRect(origin: docPt, size: .zero)
            return
        }

        // Space + Drag pan
        if isSpaceKeyDown {
            dragMode = .panCanvas
            dragLastDocPt = viewPt
            return
        }

        // Cmd+Click Monotone Auto-Select
        if event.modifierFlags.contains(.command), let buf = cachedBuffer {
            let imgPt = CGPoint(x: docPt.x - imageOrigin.x, y: docPt.y - imageOrigin.y)
            if imgPt.x >= 0, imgPt.y >= 0, Int(imgPt.x) < buf.width, Int(imgPt.y) < buf.height {
                let box = ColorAndRulerMath.floodFillBoundingBox(in: buf, seedPoint: imgPt)
                rasterSelection = box.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
                selectedAnnotationID = nil
                updateContrastForSelection()
                needsDisplay = true
                delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
                return
            }
        }

        // Check if clicking an edge of existing rasterSelection to auto-adjust ONLY that edge, or inside to move it
        if currentTool == .select, let sel = rasterSelection, let buf = cachedBuffer {
            let tol = 8.0 / zoomScale
            var hitEdge: Int?
            if abs(docPt.x - sel.minX) < tol && docPt.y >= sel.minY && docPt.y <= sel.maxY { hitEdge = 0 }
            else if abs(docPt.x - sel.maxX) < tol && docPt.y >= sel.minY && docPt.y <= sel.maxY { hitEdge = 1 }
            else if abs(docPt.y - sel.minY) < tol && docPt.x >= sel.minX && docPt.x <= sel.maxX { hitEdge = 2 }
            else if abs(docPt.y - sel.maxY) < tol && docPt.x >= sel.minX && docPt.x <= sel.maxX { hitEdge = 3 }
            if let edge = hitEdge {
                let local = sel.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)
                let adjusted = ColorAndRulerMath.adjustSingleEdge(in: buf, rect: local, edge: edge)
                rasterSelection = adjusted.offsetBy(dx: imageOrigin.x, dy: imageOrigin.y)
                updateContrastForSelection()
                needsDisplay = true
                delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
                return
            }
            if sel.contains(docPt) {
                if event.clickCount == 2 {
                    applyCropToSelection()
                    return
                }
                dragMode = .moveRasterSelection
                dragLastDocPt = docPt
                return
            }
        }

        // Check selected annotation handles first (only while a tool is active)
        if currentTool != nil,
           let selID = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == selID }) {
            let ann = annotations[idx]
            if ann.kind == .arrow {
                let mid = ann.controlPoint ?? CGPoint(x: (ann.startPoint.x + ann.endPoint.x) / 2, y: (ann.startPoint.y + ann.endPoint.y) / 2)
                let tol = 10.0 / zoomScale
                if hypot(docPt.x - ann.startPoint.x, docPt.y - ann.startPoint.y) < tol {
                    dragMode = .resizeHandle(0)
                    dragInitialAnnotation = ann
                    dragStartDocPt = docPt
                    return
                }
                if hypot(docPt.x - ann.endPoint.x, docPt.y - ann.endPoint.y) < tol {
                    dragMode = .resizeHandle(1)
                    dragInitialAnnotation = ann
                    dragStartDocPt = docPt
                    return
                }
                if hypot(docPt.x - mid.x, docPt.y - mid.y) < tol {
                    dragMode = .moveControlPoint
                    dragInitialAnnotation = ann
                    dragStartDocPt = docPt
                    return
                }
            }
            if (ann.kind == .text || ann.kind == .callout), let tail = ann.tailTarget, hypot(docPt.x - tail.x, docPt.y - tail.y) < 12 / zoomScale {
                dragMode = .moveTailTarget
                dragInitialAnnotation = ann
                return
            }
            if ann.kind != .arrow, let handleIdx = hitTestHandle(docPt, rect: ann.boundingBox) {
                dragMode = .resizeHandle(handleIdx)
                dragInitialAnnotation = ann
                dragStartDocPt = docPt
                return
            }
            // Clicking directly inside the currently selected annotation moves it (even while another tool is active)
            if ann.boundingBox.contains(docPt) && event.clickCount == 1 && currentTool != .pen && currentTool != .highlighter {
                dragMode = .moveAnnotation
                dragStartDocPt = docPt
                dragLastDocPt = docPt
                dragInitialAnnotation = ann
                return
            }
        }

        // Hit-test existing annotations (in reverse draw order)
        if currentTool == .select || event.clickCount == 2 {
            if let hitIdx = hitTestAnnotation(at: docPt) {
                var hit = annotations.remove(at: hitIdx)
                // Selecting brings object to frontmost z-layer within its zBucket
                annotations.append(hit)

                if event.clickCount == 2 && (hit.kind == .text || hit.kind == .callout || hit.kind == .keycap) {
                    selectedAnnotationID = hit.id
                    rasterSelection = nil
                    contrastReport = nil
                    beginInlineTextEditing(annotation: hit)
                    return
                }

                // When no tool is active, plain clicks/drags must not modify or move anything on the screenshot
                guard currentTool != nil else { return }

                selectedAnnotationID = hit.id
                rasterSelection = nil
                contrastReport = nil

                // Opt+Drag duplicates
                if event.modifierFlags.contains(.option) {
                    hit.id = UUID()
                    annotations.append(hit)
                    selectedAnnotationID = hit.id
                }

                dragMode = .moveAnnotation
                dragStartDocPt = docPt
                dragLastDocPt = docPt
                dragInitialAnnotation = hit
                needsDisplay = true
                delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: hit, rasterSelection: nil)
                return
            }
        }

        // Start tool action
        selectedAnnotationID = nil
        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)

        guard let activeTool = currentTool else {
            rasterSelection = nil
            contrastReport = nil
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: nil)
            return
        }

        if activeTool == .select {
            let start = clampToCanvas(docPt)
            dragMode = .drawRasterSelection
            dragStartDocPt = start
            rasterSelection = CGRect(origin: start, size: .zero)
            contrastReport = nil
            needsDisplay = true
            return
        }

        if activeTool == .sliceCutout {
            if let existing = sliceStripRect {
                if let hIdx = hitTestSliceHandle(docPt, strip: existing) {
                    dragMode = .resizeSliceHandle(hIdx)
                    dragInitialRect = existing
                    dragStartDocPt = docPt
                    return
                }
                let previewRect = slicePreviewHighlightRect(for: existing)
                if previewRect.contains(docPt) {
                    if event.clickCount == 2 {
                        commitSliceCutout()
                        return
                    }
                    dragMode = .moveSliceSelection
                    dragInitialRect = existing
                    dragStartDocPt = docPt
                    dragLastDocPt = docPt
                    return
                }
            }
            let start = clampToCanvas(docPt)
            dragMode = .drawSliceCutout
            dragStartDocPt = start
            sliceStripRect = CGRect(origin: start, size: .zero)
            needsDisplay = true
            return
        }

        if activeTool == .keycap {
            let prev = captureUndoState()
            let r = CGRect(x: docPt.x, y: docPt.y - fontSize * 0.7, width: 150, height: fontSize + 24)
            let ann = ZappAnnotation(
                kind: .keycap,
                rect: r,
                strokeColor: CodableColor(nsColor: strokeColor),
                text: "⌘⇧C",
                fontSize: fontSize
            )
            annotations.append(ann)
            selectedAnnotationID = ann.id
            registerUndo(actionName: "Add Keycap", previousState: prev)
            beginInlineTextEditing(annotation: ann)
            needsDisplay = true
            return
        }

        if activeTool == .callout {
            let prev = captureUndoState()
            let r = CGRect(x: docPt.x, y: docPt.y - 96, width: 280, height: 86)
            let ann = ZappAnnotation(
                kind: .callout,
                rect: r,
                strokeColor: CodableColor(nsColor: strokeColor),
                fillColor: CodableColor(r: 0.12, g: 0.13, b: 0.17, a: 0.94),
                text: "Callout note",
                fontSize: fontSize,
                hasPointerTail: true,
                tailTarget: CGPoint(x: r.minX + 36, y: r.maxY + 32)
            )
            annotations.append(ann)
            selectedAnnotationID = ann.id
            registerUndo(actionName: "Add Callout", previousState: prev)
            beginInlineTextEditing(annotation: ann)
            needsDisplay = true
            return
        }

        if activeTool == .stepCounter {
            let prev = captureUndoState()
            let r = CGRect(x: docPt.x - 26, y: docPt.y - 26, width: 52, height: 52)
            let ann = ZappAnnotation(
                kind: .stepCounter,
                rect: r,
                strokeColor: CodableColor(nsColor: strokeColor),
                stepNumber: stepCounterNext
            )
            stepCounterNext += 1
            annotations.append(ann)
            selectedAnnotationID = ann.id
            registerUndo(actionName: "Add Step", previousState: prev)
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: ann, rasterSelection: nil)
            return
        }

        if activeTool == .text {
            let prev = captureUndoState()
            let r = CGRect(x: docPt.x, y: docPt.y - fontSize * 0.7, width: 240, height: fontSize + 24)
            let pillFill = textPillEnabled
                ? Self.contrastPillColor(for: strokeColor)
                : CodableColor(r: 0, g: 0, b: 0, a: 0)
            let tailPt: CGPoint? = textHasPointerTail ? CGPoint(x: r.midX - 24, y: r.maxY + 28) : nil
            let ann = ZappAnnotation(
                kind: .text,
                rect: r,
                strokeColor: CodableColor(nsColor: strokeColor),
                fillColor: pillFill,
                isRough: isRoughStyle,
                roughSeed: UInt32.random(in: 1...99999),
                text: "Text",
                fontSize: fontSize,
                hasPointerTail: textHasPointerTail,
                tailTarget: tailPt
            )
            annotations.append(ann)
            selectedAnnotationID = ann.id
            registerUndo(actionName: "Add Text", previousState: prev)
            beginInlineTextEditing(annotation: ann)
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: ann, rasterSelection: nil)
            needsDisplay = true
            return
        }

        // Drag-drawn tools
        dragMode = .drawAnnotation
        dragStartDocPt = docPt
        dragLastDocPt = docPt
        draftAnnotation = makeDraftAnnotation(at: docPt, flags: event.modifierFlags)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        let docPt = viewToDoc(viewPt)
        cursorDocPt = docPt

        switch dragMode {
        case .none:
            break
        case .panCanvas:
            panOffset.x += viewPt.x - dragLastDocPt.x
            panOffset.y += viewPt.y - dragLastDocPt.y
            dragLastDocPt = viewPt
        case .rubberBandZoom:
            zRubberBandRect = CGRect(
                x: min(dragStartDocPt.x, docPt.x),
                y: min(dragStartDocPt.y, docPt.y),
                width: abs(docPt.x - dragStartDocPt.x),
                height: abs(docPt.y - dragStartDocPt.y)
            )
        case .drawRasterSelection:
            let clamped = clampToCanvas(docPt)
            rasterSelection = CGRect(
                x: min(dragStartDocPt.x, clamped.x),
                y: min(dragStartDocPt.y, clamped.y),
                width: abs(clamped.x - dragStartDocPt.x),
                height: abs(clamped.y - dragStartDocPt.y)
            )
        case .drawSliceCutout:
            let originPt = clampToCanvas(dragStartDocPt)
            let clamped = clampToCanvas(docPt)
            sliceStripRect = CGRect(
                x: min(originPt.x, clamped.x),
                y: min(originPt.y, clamped.y),
                width: abs(clamped.x - originPt.x),
                height: abs(clamped.y - originPt.y)
            )
            notifyInspector()
        case .moveSliceSelection:
            if var strip = sliceStripRect {
                strip.origin.x += docPt.x - dragLastDocPt.x
                strip.origin.y += docPt.y - dragLastDocPt.y
                sliceStripRect = clampRectInsideCanvas(strip)
                dragLastDocPt = docPt
                notifyInspector()
            }
        case .resizeSliceHandle(let handle):
            guard let existing = sliceStripRect else { break }
            let pt = clampToCanvas(docPt)
            let minSide: CGFloat = 6
            var minX = existing.minX
            var maxX = existing.maxX
            var minY = existing.minY
            var maxY = existing.maxY
            // 0:NW 1:NE 2:SW 3:SE 4:N 5:S 6:W 7:E
            if handle == 0 || handle == 2 || handle == 6 {
                minX = min(pt.x, maxX - minSide)
            }
            if handle == 1 || handle == 3 || handle == 7 {
                maxX = max(pt.x, minX + minSide)
            }
            if handle == 0 || handle == 1 || handle == 4 {
                minY = min(pt.y, maxY - minSide)
            }
            if handle == 2 || handle == 3 || handle == 5 {
                maxY = max(pt.y, minY + minSide)
            }
            sliceStripRect = CGRect(x: minX, y: minY, width: max(minSide, maxX - minX), height: max(minSide, maxY - minY))
            notifyInspector()
        case .moveAnnotation:
            guard let id = selectedAnnotationID,
                  let idx = annotations.firstIndex(where: { $0.id == id }) else { break }
            let dx = docPt.x - dragLastDocPt.x
            let dy = docPt.y - dragLastDocPt.y
            annotations[idx].translate(dx: dx, dy: dy)
            if annotations[idx].kind == .imageOverlay {
                expandCanvasToInclude(annotations[idx].boundingBox)
            } else if annotations[idx].kind == .magnifier || annotations[idx].kind == .pixelate || annotations[idx].kind == .blur || annotations[idx].kind == .spotlight {
                annotations[idx].rect = clampRectInsideCanvas(annotations[idx].rect)
            }
            dragLastDocPt = docPt
        case .moveControlPoint:
            guard let id = selectedAnnotationID,
                  let idx = annotations.firstIndex(where: { $0.id == id }) else { break }
            if annotations[idx].arrowStyle == .straight {
                annotations[idx].arrowStyle = .curved
            }
            annotations[idx].controlPoint = docPt
        case .moveTailTarget:
            guard let id = selectedAnnotationID,
                  let idx = annotations.firstIndex(where: { $0.id == id }) else { break }
            annotations[idx].tailTarget = docPt
        case .resizeHandle(let handle):
            guard let id = selectedAnnotationID,
                  let idx = annotations.firstIndex(where: { $0.id == id }) else { break }
            if annotations[idx].kind == .arrow {
                if handle == 0 { annotations[idx].startPoint = docPt }
                else { annotations[idx].endPoint = docPt }
            } else {
                let kind = annotations[idx].kind
                let shouldClamp = (kind == .magnifier || kind == .spotlight || kind == .pixelate || kind == .blur || kind == .textBlur)
                let pt = shouldClamp ? clampToCanvas(docPt) : docPt
                var r = annotations[idx].rect
                switch handle {
                case 0: r = CGRect(x: pt.x, y: pt.y, width: r.maxX - pt.x, height: r.maxY - pt.y)
                case 1: r = CGRect(x: r.minX, y: pt.y, width: pt.x - r.minX, height: r.maxY - pt.y)
                case 2: r = CGRect(x: pt.x, y: r.minY, width: r.maxX - pt.x, height: pt.y - r.minY)
                case 3: r = CGRect(x: r.minX, y: r.minY, width: pt.x - r.minX, height: pt.y - r.minY)
                default: break
                }
                if r.width >= 6 && r.height >= 6 {
                    if kind == .magnifier {
                        let s = min(r.width, r.height)
                        r = CGRect(
                            x: (handle == 0 || handle == 2) ? r.maxX - s : r.minX,
                            y: (handle == 0 || handle == 1) ? r.maxY - s : r.minY,
                            width: s,
                            height: s
                        )
                    }
                    annotations[idx].rect = shouldClamp ? clampRectInsideCanvas(r) : r
                }
            }
        case .drawAnnotation:
            updateDraftAnnotation(to: docPt, flags: event.modifierFlags)
        case .moveRasterSelection:
            if var sel = rasterSelection {
                sel.origin.x += docPt.x - dragLastDocPt.x
                sel.origin.y += docPt.y - dragLastDocPt.y
                rasterSelection = clampRectInsideCanvas(sel)
                dragLastDocPt = docPt
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        let docPt = viewToDoc(viewPt)

        switch dragMode {
        case .rubberBandZoom:
            if let r = zRubberBandRect, r.width > 12, r.height > 12 {
                zoomToRect(r)
            }
            zRubberBandRect = nil
        case .moveRasterSelection:
            updateContrastForSelection()
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
        case .drawRasterSelection:
            if let sel = rasterSelection, sel.width < 4 || sel.height < 4 {
                rasterSelection = nil
                contrastReport = nil
            } else {
                updateContrastForSelection()
            }
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: rasterSelection)
        case .drawSliceCutout:
            if var strip = sliceStripRect {
                let isValid: Bool
                switch sliceDirection {
                case .area:
                    isValid = strip.width >= 6 && strip.height >= 6
                case .horizontal:
                    isValid = strip.height >= 6
                    if isValid && strip.width < 12 {
                        strip.origin.x = max(0, min(canvasSize.width - 12, strip.origin.x))
                        strip.size.width = min(canvasSize.width - strip.origin.x, 12)
                        sliceStripRect = strip
                    }
                case .vertical:
                    isValid = strip.width >= 6
                    if isValid && strip.height < 12 {
                        strip.origin.y = max(0, min(canvasSize.height - 12, strip.origin.y))
                        strip.size.height = min(canvasSize.height - strip.origin.y, 12)
                        sliceStripRect = strip
                    }
                }
                if !isValid {
                    sliceStripRect = nil
                }
            }
            notifyInspector()
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: nil)
        case .moveSliceSelection, .resizeSliceHandle:
            notifyInspector()
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: nil, rasterSelection: nil)
        case .moveAnnotation, .resizeHandle, .moveControlPoint, .moveTailTarget:
            if let initial = dragInitialAnnotation,
               let selID = selectedAnnotationID,
               let current = annotations.first(where: { $0.id == selID }),
               initial != current {
                // Undo state captured logically by swapping initial back
                var undoSnapshot = captureUndoState()
                if let idx = undoSnapshot.annotations.firstIndex(where: { $0.id == selID }) {
                    undoSnapshot = UndoState(
                        baseImage: undoSnapshot.baseImage,
                        canvasSize: undoSnapshot.canvasSize,
                        imageOrigin: undoSnapshot.imageOrigin,
                        imageSize: undoSnapshot.imageSize,
                        annotations: undoSnapshot.annotations.enumerated().map { $0.offset == idx ? initial : $0.element },
                        backdrop: undoSnapshot.backdrop
                    )
                    registerUndo(actionName: "Transform", previousState: undoSnapshot)
                }
            }
            dragInitialAnnotation = nil
        case .drawAnnotation:
            updateDraftAnnotation(to: docPt, flags: event.modifierFlags)
            if let finished = draftAnnotation {
                draftAnnotation = nil
                let isValid: Bool
                switch finished.kind {
                case .pen, .highlighter:
                    isValid = !finished.points.isEmpty
                case .arrow:
                    isValid = hypot(finished.endPoint.x - finished.startPoint.x, finished.endPoint.y - finished.startPoint.y) > 4
                default:
                    isValid = finished.rect.width >= 4 && finished.rect.height >= 4
                }
                if isValid {
                    if finished.kind == .textBlur {
                        resolveTextBlurBoxes(for: finished)
                    } else {
                        let prev = captureUndoState()
                        annotations.append(finished)
                        selectedAnnotationID = finished.id
                        if finished.kind == .imageOverlay {
                            expandCanvasToInclude(finished.boundingBox)
                        }
                        registerUndo(actionName: "Add Annotation", previousState: prev)
                        delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: finished, rasterSelection: nil)
                    }
                }
            }
        default:
            break
        }
        dragMode = .none
        needsDisplay = true
    }

    private func makeDraftAnnotation(at pt: CGPoint, flags: NSEvent.ModifierFlags) -> ZappAnnotation {
        let fillCol = CodableColor(nsColor: strokeColor.withAlphaComponent(fillOpacity))
        let strokeCol = CodableColor(nsColor: strokeColor)
        switch currentTool {
        case .arrow:
            return ZappAnnotation(
                kind: .arrow,
                startPoint: pt,
                endPoint: pt,
                strokeColor: strokeCol,
                strokeWidth: strokeWidth,
                isRough: isRoughStyle,
                roughSeed: UInt32.random(in: 1...99999),
                arrowStyle: arrowStyle,
                isDoubleHeaded: arrowDoubleHeaded || flags.contains(.command)
            )
        case .rectangle:
            return ZappAnnotation(kind: .rectangle, rect: CGRect(origin: pt, size: .zero), strokeColor: strokeCol, fillColor: fillCol, strokeWidth: strokeWidth, isRough: isRoughStyle, roughSeed: UInt32.random(in: 1...99999))
        case .oval:
            return ZappAnnotation(kind: .oval, rect: CGRect(origin: pt, size: .zero), strokeColor: strokeCol, fillColor: fillCol, strokeWidth: strokeWidth, isRough: isRoughStyle, roughSeed: UInt32.random(in: 1...99999))
        case .pen:
            return ZappAnnotation(kind: .pen, points: [pt], strokeColor: strokeCol, strokeWidth: strokeWidth, penSmoothness: penSmoothness, penVariableWidth: penVariableWidth)
        case .highlighter:
            return ZappAnnotation(kind: .highlighter, points: [pt], strokeColor: strokeCol, strokeWidth: strokeWidth, highlighterCap: highlighterCap)
        case .spotlight:
            return ZappAnnotation(kind: .spotlight, rect: CGRect(origin: pt, size: .zero), cornerRadius: 14, spotlightDimLevel: spotlightDimLevel)
        case .magnifier:
            return ZappAnnotation(kind: .magnifier, rect: CGRect(origin: pt, size: .zero), strokeColor: strokeCol, magnification: magnifierZoom)
        case .pixelate:
            return ZappAnnotation(kind: .pixelate, rect: CGRect(origin: pt, size: .zero), redactionScale: max(6, redactionScale))
        case .blur:
            return ZappAnnotation(kind: .blur, rect: CGRect(origin: pt, size: .zero), redactionScale: max(6, redactionScale))
        case .textBlur:
            return ZappAnnotation(kind: .textBlur, rect: CGRect(origin: pt, size: .zero), textRedactMode: textRedactMode)
        default:
            return ZappAnnotation(kind: .rectangle, rect: CGRect(origin: pt, size: .zero))
        }
    }

    private func updateDraftAnnotation(to pt: CGPoint, flags: NSEvent.ModifierFlags) {
        guard var draft = draftAnnotation else { return }
        switch draft.kind {
        case .arrow:
            var snappedPt = pt
            if flags.contains(.shift) {
                let dx = pt.x - dragStartDocPt.x
                let dy = pt.y - dragStartDocPt.y
                let dist = hypot(dx, dy)
                if dist > 2 {
                    let angle = atan2(dy, dx)
                    let snappedAngle = round(angle / (.pi / 4)) * (.pi / 4)
                    snappedPt = CGPoint(
                        x: dragStartDocPt.x + cos(snappedAngle) * dist,
                        y: dragStartDocPt.y + sin(snappedAngle) * dist
                    )
                }
            }
            if flags.contains(.command) {
                draft.startPoint = snappedPt
                draft.endPoint = dragStartDocPt
            } else {
                draft.startPoint = dragStartDocPt
                draft.endPoint = snappedPt
            }
            if draft.arrowStyle == .curved {
                let midX = (draft.startPoint.x + draft.endPoint.x) / 2
                let midY = (draft.startPoint.y + draft.endPoint.y) / 2
                draft.controlPoint = CGPoint(x: midX, y: midY - 36)
            }
        case .highlighter:
            if flags.contains(.shift) {
                let dx = abs(pt.x - dragStartDocPt.x)
                let dy = abs(pt.y - dragStartDocPt.y)
                let straightPt = dx >= dy
                    ? CGPoint(x: pt.x, y: dragStartDocPt.y)
                    : CGPoint(x: dragStartDocPt.x, y: pt.y)
                draft.points = [dragStartDocPt, straightPt]
            } else if let last = draft.points.last, hypot(pt.x - last.x, pt.y - last.y) >= 1.5 {
                draft.points.append(pt)
            }
        case .pen:
            if let last = draft.points.last, hypot(pt.x - last.x, pt.y - last.y) >= 1.5 {
                draft.points.append(pt)
            }
        default:
            let shouldClamp = (draft.kind == .magnifier || draft.kind == .spotlight || draft.kind == .pixelate || draft.kind == .blur || draft.kind == .textBlur)
            let clampedPt = shouldClamp ? clampToCanvas(pt) : pt
            let originPt = shouldClamp ? clampToCanvas(dragStartDocPt) : dragStartDocPt
            var dx = clampedPt.x - originPt.x
            var dy = clampedPt.y - originPt.y
            if flags.contains(.shift) || draft.kind == .magnifier {
                var side = max(abs(dx), abs(dy))
                if shouldClamp {
                    let maxX = dx >= 0 ? (canvasSize.width - originPt.x) : originPt.x
                    let maxY = dy >= 0 ? (canvasSize.height - originPt.y) : originPt.y
                    side = min(side, max(0, min(maxX, maxY)))
                }
                dx = dx >= 0 ? side : -side
                dy = dy >= 0 ? side : -side
            }
            let endPt = CGPoint(x: originPt.x + dx, y: originPt.y + dy)
            draft.rect = CGRect(
                x: min(originPt.x, endPt.x),
                y: min(originPt.y, endPt.y),
                width: abs(endPt.x - originPt.x),
                height: abs(endPt.y - originPt.y)
            )
        }
        draftAnnotation = draft
    }

    private func clampToCanvas(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(canvasSize.width, pt.x)),
            y: max(0, min(canvasSize.height, pt.y))
        )
    }

    private func clampRectInsideCanvas(_ r: CGRect) -> CGRect {
        let w = min(r.width, canvasSize.width)
        let h = min(r.height, canvasSize.height)
        return CGRect(
            x: max(0, min(canvasSize.width - w, r.minX)),
            y: max(0, min(canvasSize.height - h, r.minY)),
            width: w,
            height: h
        )
    }

    private func resolveTextBlurBoxes(for draft: ZappAnnotation) {
        let localRect = draft.rect.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)
        let img = baseImage
        let origin = imageOrigin
        Task {
            let boxes = (try? await VisionEngine.detectTextBoxes(in: img, restrictedToPixelRect: localRect)) ?? []
            await MainActor.run {
                var finalAnn = draft
                finalAnn.textRedactSubRects = boxes.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
                let prev = self.captureUndoState()
                self.annotations.append(finalAnn)
                self.selectedAnnotationID = finalAnn.id
                self.registerUndo(actionName: "Text Redact", previousState: prev)
                self.needsDisplay = true
            }
        }
    }

    // MARK: - Keyboard Shortcuts Inside Editor

    override func flagsChanged(with event: NSEvent) {
        rulerOuterBounds = event.modifierFlags.contains(.shift)
        updateGuidePreview(flags: event.modifierFlags)
        if rulerPreview != nil || currentTool == .ruler {
            updateRulerAtCursor(outer: rulerOuterBounds)
        }
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if activeTextEditor != nil {
            return super.performKeyEquivalent(with: event)
        }
        let code = Int(event.keyCode)
        let flags = event.modifierFlags
        if flags.contains(.command) && !flags.contains(.control) {
            switch code {
            case kVK_ANSI_0: zoom100Percent(); return true
            case kVK_ANSI_1: zoomFitWindow(); return true
            case kVK_ANSI_2: zoomToSelectionFit(); return true
            case kVK_ANSI_Equal, kVK_ANSI_KeypadPlus: zoomStep(factor: 1.25); return true
            case kVK_ANSI_Minus, kVK_ANSI_KeypadMinus: zoomStep(factor: 0.8); return true
            case kVK_ANSI_D: duplicateSelectedAnnotation(); return true
            case kVK_ANSI_R:
                if flags.contains(.shift) { rasterizeAnnotations() }
                else { updateSelectedAnnotation { $0.roughSeed = UInt32.random(in: 1...99999); $0.isRough = true } }
                return true
            case kVK_ANSI_T:
            if flags.contains(.shift) { autoTrimWhitespace(); return true }
            return false
        case kVK_Return, kVK_ANSI_KeypadEnter:
                if let selID = selectedAnnotationID, let idx = annotations.firstIndex(where: { $0.id == selID }) {
                    let kind = annotations[idx].kind
                    if kind == .rulerImprint {
                        updateSelectedAnnotation { $0.kind = .arrow; $0.isDoubleHeaded = true; $0.strokeWidth = 3.5 }
                        return true
                    } else if kind == .pen {
                        updateSelectedAnnotation { $0.penVariableWidth.toggle() }
                        return true
                    } else if kind == .highlighter {
                        updateSelectedAnnotation { $0.highlighterCap = ($0.highlighterCap == .round ? .square : .round) }
                        return true
                    }
                }
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let code = Int(event.keyCode)
        let flags = event.modifierFlags

        // Space for panning
        if code == kVK_Space {
            isSpaceKeyDown = true
            return
        }

        // Opt+S / Opt+D Alignment Guides
        if flags.contains(.option) && code == kVK_ANSI_S {
            isOptSGuideHeld = true
            isOptDGuideHeld = false
            updateGuidePreview(flags: flags)
            needsDisplay = true
            return
        }
        if flags.contains(.option) && code == kVK_ANSI_D {
            isOptDGuideHeld = true
            isOptSGuideHeld = false
            updateGuidePreview(flags: flags)
            needsDisplay = true
            return
        }

        // Z key for rubber-band zoom
        if code == kVK_ANSI_Z && !flags.contains(.command) {
            isZKeyDown = true
            return
        }

        // Tab -> Copy pixel HEX under cursor
        if code == kVK_Tab {
            if let px = pixelInfoAtCursor() {
                ExportManager.copyTextToClipboard(px.hexWithHash)
                ToastHUD.shared.show(message: "Copied \(px.hexWithHash)", symbol: "eyedropper.halffull", subtitle: px.oklchString)
            }
            return
        }

        // Arrow keys -> Screen Ruler when no annotation selected (or tool == .ruler)
        if [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow].contains(code) {
            if flags.contains(.option), let selID = selectedAnnotationID, let idx = annotations.firstIndex(where: { $0.id == selID }), annotations[idx].kind == .pen {
                let delta = code == kVK_UpArrow ? 1 : (code == kVK_DownArrow ? -1 : 0)
                if delta != 0 {
                    updateSelectedAnnotation { $0.penSmoothness = max(0, min(6, $0.penSmoothness + delta)) }
                    return
                }
            }
            if selectedAnnotationID == nil || currentTool == .ruler {
                updateRulerAtCursor(outer: flags.contains(.shift))
                needsDisplay = true
                return
            } else {
                // Nudge selected annotation (1px, or 10px with Shift)
                let step: CGFloat = flags.contains(.shift) ? 10 : 1
                let dx: CGFloat = code == kVK_LeftArrow ? -step : (code == kVK_RightArrow ? step : 0)
                let dy: CGFloat = code == kVK_UpArrow ? -step : (code == kVK_DownArrow ? step : 0)
                updateSelectedAnnotation { $0.translate(dx: dx, dy: dy) }
                return
            }
        }

        // Cmd+Enter conversions (Ruler -> Double Arrow, Pen -> Variability, Highlighter -> Cap)
        if flags.contains(.command) && (code == kVK_Return || code == kVK_ANSI_KeypadEnter) {
            if let selID = selectedAnnotationID, let idx = annotations.firstIndex(where: { $0.id == selID }) {
                let kind = annotations[idx].kind
                if kind == .rulerImprint {
                    updateSelectedAnnotation {
                        $0.kind = .arrow
                        $0.isDoubleHeaded = true
                        $0.strokeWidth = 3.5
                    }
                    return
                } else if kind == .pen {
                    updateSelectedAnnotation { $0.penVariableWidth.toggle() }
                    return
                } else if kind == .highlighter {
                    updateSelectedAnnotation { $0.highlighterCap = ($0.highlighterCap == .round ? .square : .round) }
                    return
                }
            }
        }

        // Enter -> Commit slice cutout OR Crop to raster selection
        if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
            if currentTool == .sliceCutout, sliceStripRect != nil {
                commitSliceCutout()
                return
            }
            if rasterSelection != nil {
                applyCropToSelection()
                return
            }
        }

        // Delete / Backspace -> Commit slice cutout, delete annotation, or Object Removal
        if code == kVK_Delete || code == kVK_ForwardDelete {
            if currentTool == .sliceCutout, sliceStripRect != nil {
                commitSliceCutout()
                return
            }
            deleteSelectionOrObject()
            return
        }

        // Cmd shortcuts
        if flags.contains(.command) {
            switch code {
            case kVK_ANSI_0: zoom100Percent(); return
            case kVK_ANSI_1: zoomFitWindow(); return
            case kVK_ANSI_2: zoomToSelectionFit(); return
            case kVK_ANSI_Equal, kVK_ANSI_KeypadPlus: zoomStep(factor: 1.25); return
            case kVK_ANSI_Minus, kVK_ANSI_KeypadMinus: zoomStep(factor: 0.8); return
            case kVK_ANSI_D: duplicateSelectedAnnotation(); return
            case kVK_ANSI_R:
                if flags.contains(.shift) {
                    rasterizeAnnotations()
                } else {
                    updateSelectedAnnotation { $0.roughSeed = UInt32.random(in: 1...99999); $0.isRough = true }
                }
                return
            default: break
            }
        }

        // Single-key tool & zoom shortcuts
        if !flags.contains(.command) && !flags.contains(.control) {
            switch code {
            case kVK_ANSI_Q: zoomToSelectionTopLeft(); return
            case kVK_ANSI_W: zoomToSelectionBottomRight(); return
            case kVK_ANSI_V: currentTool = .select; return
            case kVK_ANSI_B: currentTool = redactUseBlur ? .blur : .pixelate; return
            case kVK_ANSI_A: currentTool = .arrow; return
            case kVK_ANSI_R: currentTool = .rectangle; return
            case kVK_ANSI_O: currentTool = .oval; return
            case kVK_ANSI_P: currentTool = .pen; return
            case kVK_ANSI_H: currentTool = .highlighter; return
            case kVK_ANSI_T: currentTool = .text; return
            case kVK_ANSI_N: currentTool = .stepCounter; return
            case kVK_ANSI_M: currentTool = .magnifier; return
            case kVK_ANSI_1...kVK_ANSI_9:
                let numMap = [kVK_ANSI_1: 1, kVK_ANSI_2: 2, kVK_ANSI_3: 3, kVK_ANSI_4: 4, kVK_ANSI_5: 5, kVK_ANSI_6: 6, kVK_ANSI_7: 7, kVK_ANSI_8: 8, kVK_ANSI_9: 9]
                if let level = numMap[code] {
                    if level == 5, let selID = selectedAnnotationID, let idx = annotations.firstIndex(where: { $0.id == selID }), annotations[idx].kind == .imageOverlay {
                        updateSelectedAnnotation { $0.opacity = ($0.opacity < 0.9 ? 1.0 : 0.5) }
                        return
                    }
                    spotlightDimLevel = level
                    if let selID = selectedAnnotationID, let idx = annotations.firstIndex(where: { $0.id == selID }), annotations[idx].kind == .spotlight {
                        updateSelectedAnnotation { $0.spotlightDimLevel = level }
                    }
                    return
                }
            default: break
            }
        }

        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        let code = Int(event.keyCode)
        if code == kVK_ANSI_Z {
            isZKeyDown = false
        } else if code == kVK_Space {
            isSpaceKeyDown = false
        } else if code == kVK_ANSI_S {
            isOptSGuideHeld = false
            guidePreview = nil
            needsDisplay = true
        } else if code == kVK_ANSI_D {
            isOptDGuideHeld = false
            guidePreview = nil
            needsDisplay = true
        }
    }

    // MARK: - Inline Text Editing

    private func beginInlineTextEditing(annotation: ZappAnnotation) {
        finishInlineTextEditing()
        editingTextAnnotationID = annotation.id
        let viewRect = CGRect(
            origin: docToView(annotation.rect.origin),
            size: CGSize(
                width: max(240, annotation.rect.width * zoomScale),
                height: max(48, annotation.rect.height * zoomScale)
            )
        )
        let tv = InlineAnnotationTextView(frame: viewRect)
        tv.string = annotation.text
        let font = NSFont.systemFont(ofSize: max(15, annotation.fontSize * zoomScale), weight: .semibold)
        tv.font = font
        tv.textColor = annotation.strokeColor.nsColor
        tv.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        tv.drawsBackground = true
        tv.isRichText = false
        tv.allowsUndo = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 600, height: 600)
        tv.wantsLayer = true
        tv.layer?.cornerRadius = 5
        tv.layer?.borderWidth = 1
        tv.layer?.borderColor = NSColor.controlAccentColor.cgColor
        tv.onTabHexRequest = { [weak self] in
            self?.pixelInfoAtCursor()?.hexWithHash
        }
        tv.onCommit = { [weak self] in
            self?.finishInlineTextEditing()
        }
        addSubview(tv)
        window?.makeFirstResponder(tv)
        tv.selectAll(nil)
        activeTextEditor = tv
    }

    static func fittedTextRectSize(text: String, fontSize: CGFloat, kind: AnnotationKind) -> CGSize {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]
        let boundsRect = (text as NSString).boundingRect(
            with: NSSize(width: 1200, height: 1200),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let padW: CGFloat = kind == .callout ? 36 : 24
        let padH: CGFloat = kind == .callout ? 26 : 16
        return CGSize(width: max(80, ceil(boundsRect.width) + padW), height: max(44, ceil(boundsRect.height) + padH))
    }

    func finishInlineTextEditing() {
        guard let tv = activeTextEditor, let id = editingTextAnnotationID else { return }
        let newText = tv.string
        tv.removeFromSuperview()
        activeTextEditor = nil
        editingTextAnnotationID = nil
        if let idx = annotations.firstIndex(where: { $0.id == id }) {
            let prev = captureUndoState()
            let fallback = annotations[idx].kind == .keycap ? "⌘⇧C" : "Text"
            annotations[idx].text = newText.isEmpty ? fallback : newText
            annotations[idx].rect.size = Self.fittedTextRectSize(
                text: annotations[idx].text,
                fontSize: annotations[idx].fontSize,
                kind: annotations[idx].kind
            )
            registerUndo(actionName: "Edit Text", previousState: prev)
            needsDisplay = true
            delegate?.canvasViewDidUpdateSelection(self, selectedAnnotation: annotations[idx], rasterSelection: rasterSelection)
        }
    }

    // MARK: - Inspector, Ruler, Guides & Hit Testing

    private func updateGuidePreview(flags: NSEvent.ModifierFlags) {
        if !flags.contains(.option) {
            isOptSGuideHeld = false
            isOptDGuideHeld = false
            guidePreview = nil
            return
        }
        if isOptSGuideHeld {
            guidePreview = (true, cursorDocPt.x)
        } else if isOptDGuideHeld {
            guidePreview = (false, cursorDocPt.y)
        } else {
            guidePreview = nil
        }
    }

    private func updateRulerAtCursor(outer: Bool) {
        guard let buf = cachedBuffer else { return }
        let imgPt = CGPoint(x: cursorDocPt.x - imageOrigin.x, y: cursorDocPt.y - imageOrigin.y)
        guard imgPt.x >= 0, imgPt.y >= 0, Int(imgPt.x) < buf.width, Int(imgPt.y) < buf.height else {
            rulerPreview = nil
            return
        }
        rulerPreview = ColorAndRulerMath.measureRuler(
            in: buf,
            at: imgPt,
            sensitivity: rulerSensitivity,
            outerBounds: outer
        )
    }

    private func updateContrastForSelection() {
        guard let sel = rasterSelection, let buf = cachedBuffer else {
            contrastReport = nil
            return
        }
        let imgRect = sel.offsetBy(dx: -imageOrigin.x, dy: -imageOrigin.y)
        contrastReport = ColorAndRulerMath.analyzeContrast(in: buf, pixelRect: imgRect)
    }

    private func pixelInfoAtCursor() -> PixelColorInfo? {
        guard let buf = cachedBuffer else { return nil }
        let ix = Int(round(cursorDocPt.x - imageOrigin.x))
        let iy = Int(round(cursorDocPt.y - imageOrigin.y))
        guard ix >= 0, iy >= 0, ix < buf.width, iy < buf.height else { return nil }
        return buf.pixel(x: ix, y: iy)
    }

    private func notifyInspector() {
        delegate?.canvasViewDidUpdateInspector(
            self,
            pixelColor: pixelInfoAtCursor(),
            cursorPos: cursorDocPt,
            zoom: zoomScale,
            selectionRect: rasterSelection ?? sliceStripRect
        )
    }

    private func hitTestAnnotation(at pt: CGPoint) -> Int? {
        let sortedIndices = annotations.indices.sorted {
            if annotations[$0].zBucket != annotations[$1].zBucket {
                return annotations[$0].zBucket > annotations[$1].zBucket
            }
            return $0 > $1
        }
        for idx in sortedIndices {
            let box = annotations[idx].boundingBox.insetBy(dx: -6, dy: -6)
            if box.contains(pt) {
                return idx
            }
        }
        return nil
    }

    private func hitTestHandle(_ pt: CGPoint, rect: CGRect) -> Int? {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ]
        let tol = 9.0 / zoomScale
        for (i, c) in corners.enumerated() {
            if hypot(pt.x - c.x, pt.y - c.y) <= tol { return i }
        }
        return nil
    }

    private func hitTestSliceHandle(_ pt: CGPoint, strip: CGRect) -> Int? {
        let tol = 10.0 / zoomScale
        switch sliceDirection {
        case .horizontal:
            guard pt.x >= -tol && pt.x <= canvasSize.width + tol else { return nil }
            if abs(pt.y - strip.minY) <= tol { return 4 }
            if abs(pt.y - strip.maxY) <= tol { return 5 }
            return nil
        case .vertical:
            guard pt.y >= -tol && pt.y <= canvasSize.height + tol else { return nil }
            if abs(pt.x - strip.minX) <= tol { return 6 }
            if abs(pt.x - strip.maxX) <= tol { return 7 }
            return nil
        case .area:
            if let corner = hitTestHandle(pt, rect: strip) { return corner }
            if abs(pt.y - strip.minY) <= tol && pt.x >= strip.minX - tol && pt.x <= strip.maxX + tol { return 4 }
            if abs(pt.y - strip.maxY) <= tol && pt.x >= strip.minX - tol && pt.x <= strip.maxX + tol { return 5 }
            if abs(pt.x - strip.minX) <= tol && pt.y >= strip.minY - tol && pt.y <= strip.maxY + tol { return 6 }
            if abs(pt.x - strip.maxX) <= tol && pt.y >= strip.minY - tol && pt.y <= strip.maxY + tol { return 7 }
            return nil
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)

        // Workspace backdrop
        ctx.setFillColor(NSColor(calibratedWhite: 0.105, alpha: 1.0).cgColor)
        ctx.fill(bounds)

        let origin = effectiveContentOrigin()

        // Optional Backdrop & Window Chrome preview
        let rawChromeH: CGFloat = backdrop.showWindowChrome ? max(36, backdrop.windowChromeHeight) : 0
        let chromeH = rawChromeH * zoomScale
        let fullCardRect = CGRect(
            x: origin.x,
            y: origin.y - chromeH,
            width: canvasSize.width * zoomScale,
            height: canvasSize.height * zoomScale + chromeH
        )
        if backdrop.enabled {
            let pad = backdrop.padding * zoomScale
            var bgRect = fullCardRect.insetBy(dx: -pad, dy: -pad)
            if let ratio = backdrop.aspectRatio.numericRatio {
                let cur = bgRect.width / max(1, bgRect.height)
                if cur < ratio {
                    let nw = bgRect.height * ratio
                    bgRect = CGRect(x: bgRect.midX - nw / 2, y: bgRect.minY, width: nw, height: bgRect.height)
                } else {
                    let nh = bgRect.width / ratio
                    bgRect = CGRect(x: bgRect.minX, y: bgRect.midY - nh / 2, width: bgRect.width, height: nh)
                }
            }
            if let cs = CGColorSpace(name: CGColorSpace.sRGB),
               let grad = CGGradient(colorsSpace: cs, colors: [backdrop.gradientStart.cgColor, backdrop.gradientMid.cgColor, backdrop.gradientEnd.cgColor] as CFArray, locations: [0, 0.5, 1]) {
                ctx.saveGState()
                ctx.clip(to: bgRect)
                ctx.drawLinearGradient(grad, start: CGPoint(x: bgRect.minX, y: bgRect.minY), end: CGPoint(x: bgRect.maxX, y: bgRect.maxY), options: [])
                ctx.restoreGState()
            }
        }

        let maxViewR = min(fullCardRect.width, fullCardRect.height) / 2
        let cardCornerView = min(max(0, backdrop.cornerRadius * zoomScale), maxViewR)
        let cardPathView = CGPath(roundedRect: fullCardRect, cornerWidth: cardCornerView, cornerHeight: cardCornerView, transform: nil)

        // Transparency layer casts shadow directly from the actual alpha silhouette (zero black boxes behind transparent regions)
        let useCardShadow = backdrop.shadowRadius > 0 && (!baseImageHasTransparentCorners || backdrop.enabled || backdrop.showWindowChrome)
        ctx.saveGState()
        if useCardShadow {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -backdrop.shadowRadius * 0.35 * zoomScale),
                blur: backdrop.shadowRadius * zoomScale,
                color: NSColor.black.withAlphaComponent(backdrop.shadowOpacity).cgColor
            )
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        if backdrop.showWindowChrome {
            let barRect = CGRect(x: origin.x, y: origin.y - chromeH, width: canvasSize.width * zoomScale, height: chromeH)
            ctx.saveGState()
            ctx.addPath(cardPathView)
            ctx.clip()

            let barBG = backdrop.windowChromeDark
                ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0)
                : NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0)
            ctx.setFillColor(barBG.cgColor)
            ctx.fill(barRect)

            // Crisp hairline divider along bottom edge of titlebar
            ctx.setFillColor(
                backdrop.windowChromeDark
                    ? NSColor.white.withAlphaComponent(0.10).cgColor
                    : NSColor.black.withAlphaComponent(0.08).cgColor
            )
            ctx.fill(CGRect(x: barRect.minX, y: barRect.maxY - max(1, zoomScale), width: barRect.width, height: max(1, zoomScale)))

            let dotD = max(5, min(18 * zoomScale, chromeH * 0.27))
            let dotGap = dotD * 1.55
            let leftPad = max(10 * zoomScale, chromeH * 0.34)
            let dotColors: [NSColor] = [.systemRed, .systemYellow, .systemGreen]
            for (idx, c) in dotColors.enumerated() {
                ctx.setFillColor(c.cgColor)
                ctx.fillEllipse(in: CGRect(
                    x: barRect.minX + leftPad + CGFloat(idx) * dotGap,
                    y: barRect.midY - dotD / 2,
                    width: dotD,
                    height: dotD
                ))
            }
            if !backdrop.windowChromeTitle.isEmpty {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                paragraph.lineBreakMode = .byTruncatingTail
                let titleFont = NSFont.systemFont(ofSize: max(9, chromeH * 0.30), weight: .semibold)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: titleFont,
                    .foregroundColor: backdrop.windowChromeDark ? NSColor.white.withAlphaComponent(0.88) : NSColor.black.withAlphaComponent(0.78),
                    .paragraphStyle: paragraph
                ]
                let str = backdrop.windowChromeTitle as NSString
                let sz = str.size(withAttributes: attrs)
                let textClearX = leftPad + dotGap * 3 + 10 * zoomScale
                let availW = max(20, barRect.width - textClearX * 2)
                let drawRect = CGRect(
                    x: barRect.minX + textClearX,
                    y: barRect.midY - sz.height / 2,
                    width: availW,
                    height: sz.height
                )
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                str.draw(in: drawRect, withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
            ctx.restoreGState()
        }

        // Draw base image clipped uniformly inside the same card layer
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: zoomScale, y: zoomScale)
        ctx.interpolationQuality = zoomScale >= 2.0 ? .none : .high

        if backdrop.showWindowChrome {
            let unifiedDocRect = CGRect(x: 0, y: -rawChromeH, width: canvasSize.width, height: canvasSize.height + rawChromeH)
            let r = min(max(0, backdrop.cornerRadius), min(unifiedDocRect.width, unifiedDocRect.height) / 2)
            ctx.addPath(CGPath(roundedRect: unifiedDocRect, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.clip()
        } else if backdrop.enabled || (backdrop.cornerRadius > 0 && !baseImageHasTransparentCorners) {
            let targetClipRect = backdrop.enabled ? CGRect(origin: .zero, size: canvasSize) : CGRect(origin: imageOrigin, size: imageSize)
            let r = min(max(0, backdrop.cornerRadius), min(targetClipRect.width, targetClipRect.height) / 2)
            ctx.addPath(CGPath(roundedRect: targetClipRect, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.clip()
        }
        ctx.translateBy(x: imageOrigin.x, y: imageOrigin.y + imageSize.height)
        ctx.scaleBy(x: 1, y: -1)
        let displayBase: CGImage
        if colorVisionMode == .normal {
            displayBase = baseImage
        } else {
            if simulatedBaseImage == nil {
                simulatedBaseImage = BackdropRenderer.applyColorVisionSimulation(baseImage, mode: colorVisionMode)
            }
            displayBase = simulatedBaseImage ?? baseImage
        }
        ctx.draw(displayBase, in: CGRect(origin: .zero, size: imageSize))
        ctx.restoreGState()

        ctx.endTransparencyLayer()
        ctx.restoreGState()

        // Document coordinate transform for sharp annotations & overlays
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: zoomScale, y: zoomScale)
        ctx.interpolationQuality = zoomScale >= 2.0 ? .none : .high

        // Draw all committed annotations + live draft
        var toDraw = annotations.sorted { $0.zBucket < $1.zBucket }
        if let draft = draftAnnotation {
            toDraw.append(draft)
        }
        for ann in toDraw {
            if ann.id == editingTextAnnotationID { continue }
            BackdropRenderer.drawAnnotation(ann, in: ctx, baseImage: baseImage, imageOrigin: imageOrigin, canvasSize: canvasSize)
        }

        // Draw selection handles on selected annotation
        if let selID = selectedAnnotationID, let sel = annotations.first(where: { $0.id == selID }) {
            let handleSize = 7.0 / zoomScale
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            if sel.kind == .arrow {
                let endpoints = [sel.startPoint, sel.endPoint]
                ctx.setFillColor(NSColor.white.cgColor)
                for p in endpoints {
                    let hr = CGRect(x: p.x - handleSize / 2, y: p.y - handleSize / 2, width: handleSize, height: handleSize)
                    ctx.fillEllipse(in: hr)
                    ctx.strokeEllipse(in: hr)
                }
                let mid = sel.controlPoint ?? CGPoint(x: (sel.startPoint.x + sel.endPoint.x) / 2, y: (sel.startPoint.y + sel.endPoint.y) / 2)
                ctx.setFillColor(NSColor.systemYellow.cgColor)
                ctx.fillEllipse(in: CGRect(x: mid.x - handleSize / 2, y: mid.y - handleSize / 2, width: handleSize, height: handleSize))
            } else {
                let box = sel.boundingBox
                ctx.stroke(box)
                let corners = [
                    CGPoint(x: box.minX, y: box.minY),
                    CGPoint(x: box.maxX, y: box.minY),
                    CGPoint(x: box.minX, y: box.maxY),
                    CGPoint(x: box.maxX, y: box.maxY)
                ]
                ctx.setFillColor(NSColor.white.cgColor)
                for c in corners {
                    let hr = CGRect(x: c.x - handleSize / 2, y: c.y - handleSize / 2, width: handleSize, height: handleSize)
                    ctx.fill(hr)
                    ctx.stroke(hr)
                }
                if (sel.kind == .text || sel.kind == .callout), sel.hasPointerTail, let tail = sel.tailTarget {
                    ctx.setFillColor(NSColor.systemYellow.cgColor)
                    ctx.setStrokeColor(NSColor.black.cgColor)
                    let tr = CGRect(x: tail.x - handleSize * 0.65, y: tail.y - handleSize * 0.65, width: handleSize * 1.3, height: handleSize * 1.3)
                    ctx.fillEllipse(in: tr)
                    ctx.strokeEllipse(in: tr)
                }
            }
        }

        // Raster selection marquee
        if let sel = rasterSelection {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            ctx.stroke(sel)
            ctx.setStrokeColor(NSColor.systemBlue.cgColor)
            ctx.setLineDash(phase: 0, lengths: [4 / zoomScale, 4 / zoomScale])
            ctx.stroke(sel)
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // Slice Cutout interactive area / strip preview with adjustable handles
        if let strip = sliceStripRect {
            let highlight = slicePreviewHighlightRect(for: strip)
            ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.28).cgColor)
            ctx.fill(highlight)

            // Crisp dual-contrast border
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            ctx.stroke(highlight)
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            ctx.setLineDash(phase: 0, lengths: [6 / zoomScale, 4 / zoomScale])
            ctx.stroke(highlight)
            ctx.setLineDash(phase: 0, lengths: [])

            // Edge/corner drag grips so user can fine-tune independently before cutting
            let gripSize = 8.0 / zoomScale
            var grips: [CGPoint] = []
            switch sliceDirection {
            case .horizontal:
                grips = [
                    CGPoint(x: highlight.midX, y: highlight.minY),
                    CGPoint(x: highlight.midX, y: highlight.maxY)
                ]
            case .vertical:
                grips = [
                    CGPoint(x: highlight.minX, y: highlight.midY),
                    CGPoint(x: highlight.maxX, y: highlight.midY)
                ]
            case .area:
                grips = [
                    CGPoint(x: highlight.minX, y: highlight.minY),
                    CGPoint(x: highlight.maxX, y: highlight.minY),
                    CGPoint(x: highlight.minX, y: highlight.maxY),
                    CGPoint(x: highlight.maxX, y: highlight.maxY),
                    CGPoint(x: highlight.midX, y: highlight.minY),
                    CGPoint(x: highlight.midX, y: highlight.maxY),
                    CGPoint(x: highlight.minX, y: highlight.midY),
                    CGPoint(x: highlight.maxX, y: highlight.midY)
                ]
            }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.setLineWidth(1.4 / zoomScale)
            for g in grips {
                let gr = CGRect(x: g.x - gripSize / 2, y: g.y - gripSize / 2, width: gripSize, height: gripSize)
                ctx.fillEllipse(in: gr)
                ctx.strokeEllipse(in: gr)
            }

            let badgeText: String
            switch sliceDirection {
            case .area:
                badgeText = "Cut Area • \(Int(round(strip.width)))×\(Int(round(strip.height)))px • Press ↵ to Cut"
            case .horizontal:
                badgeText = "Cut Horiz Band • \(Int(round(strip.height)))px tall • Press ↵ to Cut"
            case .vertical:
                badgeText = "Cut Vert Band • \(Int(round(strip.width)))px wide • Press ↵ to Cut"
            }
            let badgeY = max(6 / zoomScale, highlight.minY - 26 / zoomScale)
            drawCanvasBadge(text: badgeText, at: CGPoint(x: highlight.minX + 10 / zoomScale, y: badgeY), in: ctx)
        }

        // Screen Ruler Preview
        if let ruler = rulerPreview {
            let ox = ruler.origin.x + imageOrigin.x
            let oy = ruler.origin.y + imageOrigin.y
            let lx = ruler.leftX + imageOrigin.x
            let rx = ruler.rightX + imageOrigin.x
            let ty = ruler.topY + imageOrigin.y
            let by = ruler.bottomY + imageOrigin.y

            ctx.setStrokeColor(NSColor.systemPink.cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            ctx.move(to: CGPoint(x: lx, y: oy))
            ctx.addLine(to: CGPoint(x: rx, y: oy))
            ctx.move(to: CGPoint(x: ox, y: ty))
            ctx.addLine(to: CGPoint(x: ox, y: by))
            ctx.strokePath()

            drawCanvasBadge(
                text: "\(ruler.horizontalSpan)×\(ruler.verticalSpan)px",
                at: CGPoint(x: ox + 8 / zoomScale, y: oy - 22 / zoomScale),
                in: ctx
            )
        }

        // Alignment Guide Preview
        if let guide = guidePreview {
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            ctx.setLineDash(phase: 0, lengths: [6 / zoomScale, 4 / zoomScale])
            if guide.isVertical {
                ctx.move(to: CGPoint(x: guide.pos, y: 0))
                ctx.addLine(to: CGPoint(x: guide.pos, y: canvasSize.height))
            } else {
                ctx.move(to: CGPoint(x: 0, y: guide.pos))
                ctx.addLine(to: CGPoint(x: canvasSize.width, y: guide.pos))
            }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        // Z + Drag Zoom Rubberband
        if let zb = zRubberBandRect {
            ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.16).cgColor)
            ctx.fill(zb)
            ctx.setStrokeColor(NSColor.systemBlue.cgColor)
            ctx.setLineWidth(1.5 / zoomScale)
            ctx.stroke(zb)
        }

        ctx.restoreGState()

        // WCAG / APCA Contrast Badge above raster selection (screen space)
        contrastBadgeRect = .zero
        if let sel = rasterSelection, let report = contrastReport, sel.width > 8, sel.height > 8 {
            let label = showAPCAInsteadOfWCAG ? report.apcaLabel : report.wcagLabel
            let topMid = docToView(CGPoint(x: sel.midX, y: sel.minY))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let sz = (label as NSString).size(withAttributes: attrs)
            let pill = CGRect(x: topMid.x - sz.width / 2 - 8, y: max(8, topMid.y - sz.height - 14), width: sz.width + 16, height: sz.height + 8)
            contrastBadgeRect = pill
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.84).cgColor)
            ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            (label as NSString).draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 4), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
        ctx.restoreGState()
    }

    private func drawCanvasBadge(text: String, at docPt: CGPoint, in ctx: CGContext) {
        let inv = 1.0 / zoomScale
        ctx.saveGState()
        ctx.translateBy(x: docPt.x, y: docPt.y)
        ctx.scaleBy(x: inv, y: inv)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let pill = CGRect(x: 0, y: 0, width: sz.width + 12, height: sz.height + 6)
        ctx.setFillColor(NSColor.systemPink.cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(at: CGPoint(x: 6, y: 3), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }
}

private final class InlineAnnotationTextView: NSTextView {
    var onTabHexRequest: (() -> String?)?
    var onCommit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Tab {
            if let hex = onTabHexRequest?() {
                insertText(hex, replacementRange: selectedRange())
            }
            return
        }
        if Int(event.keyCode) == kVK_Escape || (Int(event.keyCode) == kVK_Return && !event.modifierFlags.contains(.shift)) {
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }
}
