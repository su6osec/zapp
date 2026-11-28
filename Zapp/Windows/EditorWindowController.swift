import Cocoa
import SwiftUI
import Carbon.HIToolbox
import UniformTypeIdentifiers

final class EditorWindowController: NSWindowController, NSWindowDelegate, CanvasViewDelegate {
    private let documentID: UUID
    private let sourceAppName: String
    private var sourceFileURL: URL?
    private let canvasView: CanvasView

    private var toolButtons: [EditorTool: NSButton] = [:]
    private let toolbarTools: [EditorTool] = [
        .select, .sliceCutout, .arrow, .rectangle, .oval, .pen, .highlighter,
        .spotlight, .stepCounter, .text, .callout, .magnifier, .pixelate, .blur
    ]
    private let colorWell = NSColorWell()
    private let strokeSlider = NSSlider(value: 8.0, minValue: 2.0, maxValue: 28.0, target: nil, action: nil)
    private let addPaddingButton = NSButton()
    private let statusColorSwatch = NSView()
    private let statusColorLabel = NSTextField(labelWithString: "Hover to inspect pixel • Tab copies HEX")
    private let statusZoomLabel = NSTextField(labelWithString: "100%")
    private var activePopover: NSPopover?

    init(
        cgImage: CGImage,
        sourceAppName: String,
        sourceFileURL: URL? = nil,
        snapshot: ZappDocumentSnapshot? = nil
    ) {
        self.documentID = snapshot?.id ?? UUID()
        self.sourceAppName = sourceAppName
        self.sourceFileURL = sourceFileURL
        self.canvasView = CanvasView(cgImage: cgImage, snapshot: snapshot)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let scale = screen?.backingScaleFactor ?? 2.0
        let imgPtW = CGFloat(cgImage.width) / scale
        let imgPtH = CGFloat(cgImage.height) / scale
        let winW = max(1160, min(vf.width * 0.94, imgPtW + 160))
        let winH = max(620, min(vf.height * 0.88, imgPtH + 150))
        let rect = NSRect(
            x: vf.midX - winW / 2,
            y: vf.midY - winH / 2,
            width: winW,
            height: winH
        )

        let window = EditorWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = sourceFileURL?.lastPathComponent ?? "Zapp — \(sourceAppName)"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 920, height: 480)
        window.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0)

        super.init(window: window)
        window.delegate = self
        canvasView.delegate = self

        setupLayout(in: window)
        window.makeFirstResponder(canvasView)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.canvasView)
            self.canvasView.zoomFitWindow()
            self.saveHistorySnapshot()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func appendOverlayImage(_ cgImage: CGImage) {
        canvasView.appendOverlayImage(cgImage)
    }

    // MARK: - Layout

    private func setupLayout(in window: NSWindow) {
        let root = NSView()
        root.wantsLayer = true

        // Top Toolbar (window can ONLY be dragged from this bar)
        let toolbar = EditorToolbarView()
        toolbar.material = .titlebar
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.zPosition = 10
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.spacing = 4
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false

        // Draggable Zapp logo in toolbar
        let logoDragView = DraggableLogoView(canvasView: canvasView, sourceAppName: sourceAppName)
        logoDragView.translatesAutoresizingMaskIntoConstraints = false
        logoDragView.widthAnchor.constraint(equalToConstant: 24).isActive = true
        logoDragView.heightAnchor.constraint(equalToConstant: 24).isActive = true
        topRow.addArrangedSubview(logoDragView)
        topRow.addArrangedSubview(makeToolbarDivider())

        // Tool buttons
        for (idx, tool) in toolbarTools.enumerated() {
            let btn = NSButton()
            btn.image = NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: tool.label)
            btn.toolTip = tool.tooltip
            btn.bezelStyle = .accessoryBarAction
            btn.setButtonType(.toggle)
            btn.state = (tool == canvasView.currentTool) ? .on : .off
            btn.tag = idx
            btn.target = self
            btn.action = #selector(toolButtonClicked(_:))
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 25).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 25).isActive = true
            toolButtons[tool] = btn
            topRow.addArrangedSubview(btn)
        }
        topRow.addArrangedSubview(makeToolbarDivider())

        // Color & Stroke controls
        colorWell.color = canvasView.strokeColor
        colorWell.toolTip = "Annotation Color — Pick stroke, text, and highlight color"
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 24).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 22).isActive = true
        topRow.addArrangedSubview(colorWell)

        strokeSlider.target = self
        strokeSlider.action = #selector(strokeChanged)
        strokeSlider.toolTip = "Stroke Width — Adjust thickness for arrows, shapes, and pen strokes (2–28 px)"
        strokeSlider.translatesAutoresizingMaskIntoConstraints = false
        strokeSlider.widthAnchor.constraint(equalToConstant: 56).isActive = true
        topRow.addArrangedSubview(strokeSlider)

        let styleBtn = NSButton()
        styleBtn.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Tool Style Options")
        styleBtn.toolTip = "Style Options — Adjust font size, fill opacity, arrow curve/elbow, text redaction & spotlight dim"
        styleBtn.bezelStyle = .accessoryBarAction
        styleBtn.target = self
        styleBtn.action = #selector(showStylePopover(_:))
        styleBtn.translatesAutoresizingMaskIntoConstraints = false
        styleBtn.widthAnchor.constraint(equalToConstant: 25).isActive = true
        styleBtn.heightAnchor.constraint(equalToConstant: 25).isActive = true
        topRow.addArrangedSubview(styleBtn)

        addPaddingButton.title = "+Pad"
        addPaddingButton.toolTip = "Add Padding"
        addPaddingButton.bezelStyle = .rounded
        addPaddingButton.controlSize = .small
        addPaddingButton.target = self
        addPaddingButton.action = #selector(addPaddingClicked)
        addPaddingButton.isHidden = true
        topRow.addArrangedSubview(addPaddingButton)

        let spacer = ToolbarDragSpacer()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(spacer)

        // Action Buttons (Vision, Backdrop, Transforms, Export)
        let actionSpecs: [(symbol: String, tip: String, sel: Selector)] = [
            ("text.viewfinder", "OCR & QR Code — Extract readable text or scan QR codes", #selector(showOCRPopover(_:))),
            ("eye.slash.fill", "Auto-Redact Secrets — Automatically detect and pixelate emails, API keys, tokens & IPs", #selector(autoRedactSecrets)),
            ("person.crop.rectangle", "Subject Lift (⌘⇧B) — Remove background and isolate foreground subject", #selector(liftSubject)),
            ("photo.artframe", "Backdrop & Rounded Borders — Customize corner radius, gradient frame, macOS window chrome & shadow", #selector(showBackdropPopover(_:))),
            ("rotate.right", "Rotate 90° CW — Rotate the image 90 degrees clockwise", #selector(rotateCW)),
            ("arrow.up.left.and.arrow.down.right", "Resize Image — Change output width and height", #selector(showResizePopover(_:))),
            ("pin.fill", "Pin Floating Window — Keep this image floating always-on-top", #selector(pinWindow)),
            ("doc.on.clipboard", "Copy (⌘C) — Copy finished image to clipboard", #selector(copyFullImageAction)),
            ("square.and.arrow.down", "Save (⌘S) — Save finished image to your Save Folder", #selector(saveAction))
        ]
        for spec in actionSpecs {
            let btn = NSButton()
            btn.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.tip)
            btn.toolTip = spec.tip
            btn.bezelStyle = .accessoryBarAction
            btn.target = self
            btn.action = spec.sel
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.widthAnchor.constraint(equalToConstant: 25).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 25).isActive = true
            topRow.addArrangedSubview(btn)
        }

        toolbar.addSubview(topRow)

        // Canvas
        canvasView.translatesAutoresizingMaskIntoConstraints = false

        // Bottom Status / Inspector Bar
        let statusBar = NSVisualEffectView()
        statusBar.material = .hudWindow
        statusBar.state = .active
        statusBar.wantsLayer = true
        statusBar.layer?.zPosition = 10
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        statusColorSwatch.wantsLayer = true
        statusColorSwatch.layer?.cornerRadius = 4
        statusColorSwatch.layer?.borderWidth = 1
        statusColorSwatch.layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
        statusColorSwatch.translatesAutoresizingMaskIntoConstraints = false

        statusColorLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        statusColorLabel.textColor = .labelColor
        statusColorLabel.lineBreakMode = .byTruncatingTail
        statusColorLabel.translatesAutoresizingMaskIntoConstraints = false

        statusZoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        statusZoomLabel.textColor = .secondaryLabelColor
        statusZoomLabel.alignment = .right
        statusZoomLabel.translatesAutoresizingMaskIntoConstraints = false

        let moreBtn = NSButton(title: "More ▾", target: self, action: #selector(showMoreMenu(_:)))
        moreBtn.bezelStyle = .rounded
        moreBtn.controlSize = .small
        moreBtn.translatesAutoresizingMaskIntoConstraints = false

        statusBar.addSubview(statusColorSwatch)
        statusBar.addSubview(statusColorLabel)
        statusBar.addSubview(statusZoomLabel)
        statusBar.addSubview(moreBtn)

        root.addSubview(toolbar)
        root.addSubview(canvasView)
        root.addSubview(statusBar)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44),

            topRow.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 78), // clear traffic lights
            topRow.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -10),
            topRow.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            canvasView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 28),

            statusColorSwatch.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 12),
            statusColorSwatch.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusColorSwatch.widthAnchor.constraint(equalToConstant: 14),
            statusColorSwatch.heightAnchor.constraint(equalToConstant: 14),

            statusColorLabel.leadingAnchor.constraint(equalTo: statusColorSwatch.trailingAnchor, constant: 8),
            statusColorLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusColorLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusZoomLabel.leadingAnchor, constant: -12),

            moreBtn.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -10),
            moreBtn.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),

            statusZoomLabel.trailingAnchor.constraint(equalTo: moreBtn.leadingAnchor, constant: -10),
            statusZoomLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusZoomLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 56)
        ])

        window.contentView = root
    }

    // MARK: - CanvasViewDelegate

    func canvasViewDidUpdateInspector(_ canvas: CanvasView, pixelColor: PixelColorInfo?, cursorPos: CGPoint, zoom: CGFloat, selectionRect: CGRect?) {
        statusZoomLabel.stringValue = "\(Int(round(zoom * 100)))%"
        var parts: [String] = []
        if let px = pixelColor {
            statusColorSwatch.layer?.backgroundColor = px.nsColor.cgColor
            parts.append("\(px.hexWithHash) (\(px.hexWithoutHash))")
            parts.append(px.rgbString)
            parts.append(px.oklchString)
        }
        parts.append("(\(Int(cursorPos.x)), \(Int(cursorPos.y)))")
        if let sel = selectionRect {
            parts.append("Sel: \(Int(sel.width))×\(Int(sel.height))")
        }
        statusColorLabel.stringValue = parts.joined(separator: "  •  ")
    }

    func canvasViewDidUpdateSelection(_ canvas: CanvasView, selectedAnnotation: ZappAnnotation?, rasterSelection: CGRect?) {
        addPaddingButton.isHidden = (rasterSelection == nil)
        syncToolButtons()
    }

    func canvasViewDidChangeDocument(_ canvas: CanvasView) {
        saveHistorySnapshot()
    }

    private func syncToolButtons() {
        for (tool, btn) in toolButtons {
            btn.state = (tool == canvasView.currentTool) ? .on : .off
        }
    }

    private func saveHistorySnapshot() {
        if let snap = canvasView.makeSnapshot(id: documentID, sourceAppName: sourceAppName, sourceFileURL: sourceFileURL) {
            CaptureEngine.shared.saveToHistory(snap)
        }
    }

    // MARK: - Actions

    @objc private func toolButtonClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < toolbarTools.count else { return }
        let clicked = toolbarTools[sender.tag]
        canvasView.currentTool = (canvasView.currentTool == clicked) ? nil : clicked
        syncToolButtons()
    }

    @objc private func colorChanged() {
        canvasView.strokeColor = colorWell.color
        canvasView.updateSelectedAnnotation { $0.strokeColor = CodableColor(nsColor: colorWell.color) }
    }

    @objc private func strokeChanged() {
        let w = CGFloat(strokeSlider.doubleValue)
        canvasView.strokeWidth = w
        canvasView.updateSelectedAnnotation { $0.strokeWidth = w }
    }

    @objc private func addPaddingClicked() {
        canvasView.addPaddingAroundSelection(16)
    }

    @objc func copy(_ sender: Any?) { copyAction() }
    @objc func paste(_ sender: Any?) { pasteAction() }

    @objc func copyFullImageAction() {
        let img = canvasView.compositeRasterSelectionImage() ?? canvasView.compositeFinalImage()
        guard let img else { return }
        ExportManager.copyToClipboard(cgImage: img)
        NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
        ToastHUD.shared.show(message: "Copied to Clipboard")
    }

    @objc func copyAction() {
        if canvasView.copySelectedOrImage() { return }
        guard let img = canvasView.compositeFinalImage() else { return }
        ExportManager.copyToClipboard(cgImage: img)
        NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
        ToastHUD.shared.show(message: "Copied to Clipboard")
    }

    @objc func pasteAction() {
        canvasView.pasteFromClipboardOrCopied()
    }

    @objc func saveAction() {
        guard let img = canvasView.compositeFinalImage() else { return }
        do {
            let url = try ExportManager.saveToDefaultFolder(cgImage: img, sourceAppName: sourceAppName, overrideFileURL: sourceFileURL)
            NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
            ToastHUD.shared.show(message: "Saved", subtitle: url.lastPathComponent)
        } catch {
            ToastHUD.shared.show(message: "Save Failed", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
        }
    }

    @objc func saveAsAction() {
        guard let img = canvasView.compositeFinalImage() else { return }
        ExportManager.saveWithPanel(cgImage: img, sourceAppName: sourceAppName, parentWindow: window)
    }

    @objc func rotateCW() { canvasView.rotate90(clockwise: true) }
    @objc func rotateCCW() { canvasView.rotate90(clockwise: false) }
    @objc func resetCropAction() { canvasView.resetCrop() }
    @objc func rasterizeAction() { canvasView.rasterizeAnnotations() }

    @objc func liftSubject() {
        let base = canvasView.baseImage
        Task {
            do {
                let lifted = try await VisionEngine.liftForegroundSubject(from: base)
                await MainActor.run {
                    self.canvasView.replaceBaseImageWithSubjectLift(lifted)
                    ToastHUD.shared.show(message: "Subject Lifted", symbol: "person.crop.rectangle")
                }
            } catch {
                await MainActor.run {
                    ToastHUD.shared.show(message: "Subject Lift Failed", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
                }
            }
        }
    }

    @objc func autoRedactSecrets() {
        let base = canvasView.baseImage
        Task {
            do {
                let boxes = try await VisionEngine.detectSecretBoundingBoxes(in: base)
                await MainActor.run {
                    if boxes.isEmpty {
                        ToastHUD.shared.show(message: "No Secrets Detected", symbol: "checkmark.shield")
                    } else {
                        self.canvasView.addAutoRedactPixelations(pixelRects: boxes)
                        ToastHUD.shared.show(message: "Redacted \(boxes.count) Secret(s)", symbol: "eye.slash.fill")
                    }
                }
            } catch {
                await MainActor.run {
                    ToastHUD.shared.show(message: "Redaction Error", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
                }
            }
        }
    }

    @objc private func pinWindow() {
        guard let img = canvasView.compositeFinalImage() else { return }
        let pin = PinnedWindowController(cgImage: img)
        pin.show()
    }

    @objc private func showMoreMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Add Capture Overlay...", action: #selector(addCaptureOverlay), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Auto-Trim Whitespace (⌘⇧T)", action: #selector(autoTrimWhitespaceAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Rotate 90° Counter-Clockwise", action: #selector(rotateCCW), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reset Crop", action: #selector(resetCropAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Rasterize Annotations (⌘⇧R)", action: #selector(rasterizeAction), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Save As… (⌘⇧S)", action: #selector(saveAsAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Print… (⌘⇧P)", action: #selector(printAction), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func autoTrimWhitespaceAction() {
        canvasView.autoTrimWhitespace()
    }

    @objc private func addCaptureOverlay() {
        CaptureEngine.shared.addCaptureOntoActiveEditor()
    }

    @objc func printAction() {
        guard let window, let cg = canvasView.compositeFinalImage() else { return }
        let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let imgView = NSImageView(frame: NSRect(origin: .zero, size: nsImg.size))
        imgView.image = nsImg
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.orientation = cg.width >= cg.height ? .landscape : .portrait
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .fit
        let op = NSPrintOperation(view: imgView, printInfo: printInfo)
        op.showsPrintPanel = true
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: - Popovers (OCR, Backdrop, Resize, Local AI)

    @objc private func showOCRPopover(_ sender: NSButton) {
        guard let cg = canvasView.compositeFinalImage() else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: OCRPopoverView(cgImage: cg))
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        activePopover = popover
    }

    @objc private func showBackdropPopover(_ sender: NSButton) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: BackdropPopoverView(
            config: canvasView.backdrop,
            onChange: { [weak self] newConfig in
                self?.canvasView.backdrop = newConfig
            }
        ))
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        activePopover = popover
    }

    @objc private func showResizePopover(_ sender: NSButton) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: ResizePopoverView(
            currentSize: canvasView.imageSize,
            onApply: { [weak self] newSize in
                self?.canvasView.resizeImage(to: newSize)
                self?.activePopover?.close()
            }
        ))
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        activePopover = popover
    }

    @objc private func showStylePopover(_ sender: NSButton) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: ToolStylePopoverView(canvasView: canvasView))
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        activePopover = popover
    }

    // MARK: - Esc Behavior & Window Close

    func handleEscapeKey() {
        switch AppSettings.shared.escBehavior {
        case .close:
            window?.close()
        case .copyAndClose:
            copyAction()
            window?.close()
        case .saveAndClose:
            saveAction()
            window?.close()
        case .copySaveAndClose:
            copyAction()
            saveAction()
            window?.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        saveHistorySnapshot()
        CaptureEngine.shared.unregisterEditor(self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "p" {
            if flags.contains(.shift) { printAction() }
            else { pinWindow() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // Menu command hooks
    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            handleEscapeKey()
            return
        }
        let flags = event.modifierFlags
        if flags.contains(.command) {
            if flags.contains(.shift) && event.charactersIgnoringModifiers?.lowercased() == "b" {
                liftSubject()
                return
            }
            if flags.contains(.shift) && event.charactersIgnoringModifiers?.lowercased() == "p" {
                printAction()
                return
            }
            if flags.contains(.shift) && event.charactersIgnoringModifiers?.lowercased() == "s" {
                saveAsAction()
                return
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copyAction(); return
            case "v": pasteAction(); return
            case "s": saveAction(); return
            case "p": pinWindow(); return
            case "z":
                if flags.contains(.shift) { canvasView.undoManager?.redo() }
                else { canvasView.undoManager?.undo() }
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

private final class EditorWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        (windowController as? EditorWindowController)?.handleEscapeKey()
    }
}

private final class EditorToolbarView: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private final class ToolbarDragSpacer: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private func makeToolbarDivider() -> NSView {
    let div = NSView()
    div.wantsLayer = true
    div.layer?.backgroundColor = NSColor.separatorColor.cgColor
    div.translatesAutoresizingMaskIntoConstraints = false
    div.widthAnchor.constraint(equalToConstant: 1).isActive = true
    div.heightAnchor.constraint(equalToConstant: 18).isActive = true
    return div
}

// MARK: - Draggable Toolbar Logo (NSFilePromiseProvider)

private final class DraggableLogoView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
    private weak var canvasView: CanvasView?
    private let sourceAppName: String

    init(canvasView: CanvasView, sourceAppName: String) {
        self.canvasView = canvasView
        self.sourceAppName = sourceAppName
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        toolTip = "Drag file to Finder / Slack / Browser"
        let img = NSImageView(frame: bounds.insetBy(dx: 3, dy: 3))
        img.image = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "bolt.square.fill", accessibilityDescription: "Zapp")
        img.image?.isTemplate = true
        img.contentTintColor = .controlAccentColor
        addSubview(img)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDragged(with event: NSEvent) {
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: self)
        let item = NSDraggingItem(pasteboardWriter: provider)
        item.setDraggingFrame(bounds, contents: snapshotIcon())
        beginDraggingSession(with: [item], event: event, source: self)
    }

    private func snapshotIcon() -> NSImage {
        let img = NSImage(size: bounds.size)
        img.lockFocus()
        NSImage(named: "MenuBarIcon")?.draw(in: bounds)
        img.unlockFocus()
        return img
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .generic
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        let w = Int(canvasView?.canvasSize.width ?? 800)
        let h = Int(canvasView?.canvasSize.height ?? 600)
        return ExportManager.expandFilenameTemplate(template: AppSettings.shared.filenameTemplate, sourceAppName: sourceAppName, width: w, height: h) + ".png"
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let cg = self?.canvasView?.compositeFinalImage() else {
                completionHandler(NSError(domain: "ZappDrag", code: 1))
                return
            }
            do {
                let encoded = try ExportManager.encode(cgImage: cg, mode: .png)
                try encoded.data.write(to: url, options: .atomic)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}

// MARK: - Popover SwiftUI Views

private struct OCRPopoverView: View {
    let cgImage: CGImage
    @State private var text = "Recognizing text & QR codes…"
    @State private var qrCodes: [String] = []
    @State private var removeLineBreaks = AppSettings.shared.ocrRemoveLineBreaks
    @State private var cleanDoubleSpaces = AppSettings.shared.ocrCleanDoubleSpaces
    @State private var selectedLang = AppSettings.shared.ocrLanguages.first ?? "en-US"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Apple Vision OCR & QR")
                    .font(.headline)
                Spacer()
                Picker("", selection: $selectedLang) {
                    ForEach(VisionEngine.availableLanguages, id: \.code) { l in
                        Text(l.name).tag(l.code)
                    }
                }
                .frame(width: 140)
                .onChange(of: selectedLang) { _, _ in runOCR() }
            }

            HStack(spacing: 14) {
                Toggle("Remove line breaks", isOn: $removeLineBreaks)
                    .onChange(of: removeLineBreaks) { _, _ in runOCR() }
                Toggle("Clean double spaces", isOn: $cleanDoubleSpaces)
                    .onChange(of: cleanDoubleSpaces) { _, _ in runOCR() }
            }
            .font(.caption)

            if !qrCodes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("QR / Barcodes:")
                        .font(.caption.bold())
                    ForEach(qrCodes, id: \.self) { code in
                        HStack {
                            Text(code).font(.caption).lineLimit(1)
                            Spacer()
                            Button("Copy") { ExportManager.copyTextToClipboard(code) }
                                .controlSize(.mini)
                        }
                    }
                }
                .padding(6)
                .background(Color.accentColor.opacity(0.12))
                .cornerRadius(6)
            }

            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 360, height: 180)
                .border(Color.secondary.opacity(0.25))

            HStack {
                Spacer()
                Button("Copy All Text") {
                    ExportManager.copyTextToClipboard(text)
                    ToastHUD.shared.show(message: "OCR Text Copied")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .onAppear { runOCR() }
    }

    private func runOCR() {
        Task {
            if let res = try? await VisionEngine.recognizeTextAndBarcodes(
                in: cgImage,
                languages: [selectedLang],
                removeLineBreaks: removeLineBreaks,
                cleanDoubleSpaces: cleanDoubleSpaces
            ) {
                await MainActor.run {
                    text = res.formattedText.isEmpty ? "(No text detected)" : res.formattedText
                    qrCodes = res.qrPayloads
                }
            }
        }
    }
}

private struct BackdropPopoverView: View {
    @State var config: BackdropConfig
    let onChange: (BackdropConfig) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Enable Backdrop", isOn: $config.enabled)
                .font(.headline)
                .onChange(of: config) { _, val in onChange(val) }

            HStack(spacing: 8) {
                ForEach(BackdropRenderer.presets, id: \.name) { preset in
                    Button {
                        config.enabled = true
                        config.gradientStart = CodableColor(hex: preset.start)
                        config.gradientMid = CodableColor(hex: preset.mid)
                        config.gradientEnd = CodableColor(hex: preset.end)
                        onChange(config)
                    } label: {
                        LinearGradient(
                            colors: [
                                Color(nsColor: CodableColor(hex: preset.start).nsColor),
                                Color(nsColor: CodableColor(hex: preset.end).nsColor)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: 36, height: 24)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }

            HStack {
                Text("Padding").frame(width: 72, alignment: .leading)
                Slider(value: $config.padding, in: 0...160)
                    .onChange(of: config) { _, val in onChange(val) }
            }
            HStack {
                Text("Corners").frame(width: 72, alignment: .leading)
                Slider(value: $config.cornerRadius, in: 0...64, step: 2)
                    .onChange(of: config) { _, val in onChange(val) }
                Text(config.cornerRadius <= 0 ? "Off" : "\(Int(config.cornerRadius))px")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            HStack {
                Text("Shadow").frame(width: 72, alignment: .leading)
                Slider(value: $config.shadowRadius, in: 0...60, step: 2)
                    .onChange(of: config) { _, val in onChange(val) }
                Text(config.shadowRadius <= 0 ? "Off" : "\(Int(config.shadowRadius))px")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            HStack {
                Text("Applies with or without gradient backdrop.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Set Default") {
                    AppSettings.shared.screenshotCornerRadius = config.cornerRadius
                    AppSettings.shared.screenshotShadowRadius = config.shadowRadius
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }

            Divider()

            Picker("Aspect", selection: $config.aspectRatio) {
                ForEach(BackdropAspectRatio.allCases) { r in
                    Text(r.label).tag(r)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: config.aspectRatio) { _, _ in onChange(config) }

            Toggle("macOS Window Chrome ● ● ●", isOn: $config.showWindowChrome)
                .onChange(of: config.showWindowChrome) { _, _ in onChange(config) }

            if config.showWindowChrome {
                HStack {
                    Text("Bar Size").frame(width: 72, alignment: .leading)
                    Slider(value: $config.windowChromeHeight, in: 36...120, step: 2)
                        .onChange(of: config) { _, val in onChange(val) }
                    Text("\(Int(config.windowChromeHeight))px")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                HStack {
                    Toggle("Dark Bar", isOn: $config.windowChromeDark)
                        .onChange(of: config.windowChromeDark) { _, _ in onChange(config) }
                    TextField("Window Title", text: $config.windowChromeTitle)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: config.windowChromeTitle) { _, _ in onChange(config) }
                }
            }
        }
        .padding(14)
        .frame(width: 324)
    }
}

private struct ResizePopoverView: View {
    let currentSize: CGSize
    let onApply: (CGSize) -> Void
    @State private var widthText: String
    @State private var heightText: String
    @State private var lockAspect = true

    init(currentSize: CGSize, onApply: @escaping (CGSize) -> Void) {
        self.currentSize = currentSize
        self.onApply = onApply
        _widthText = State(initialValue: "\(Int(currentSize.width))")
        _heightText = State(initialValue: "\(Int(currentSize.height))")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Resize Image").font(.headline)
            HStack {
                TextField("Width", text: $widthText)
                    .frame(width: 78)
                    .onChange(of: widthText) { _, val in
                        if lockAspect, let w = Double(val), currentSize.width > 0 {
                            heightText = "\(Int(round(w * Double(currentSize.height / currentSize.width))))"
                        }
                    }
                Text("×")
                TextField("Height", text: $heightText)
                    .frame(width: 78)
            }
            Toggle("Lock aspect ratio", isOn: $lockAspect)
            HStack {
                Button("50%") {
                    widthText = "\(Int(currentSize.width / 2))"
                    heightText = "\(Int(currentSize.height / 2))"
                }
                Spacer()
                Button("Apply") {
                    if let w = Double(widthText), let h = Double(heightText) {
                        onApply(CGSize(width: w, height: h))
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 230)
    }
}

private struct ToolStylePopoverView: View {
    let canvasView: CanvasView
    @State private var fillOpacity: Double
    @State private var fontSize: Double
    @State private var arrowStyle: ArrowStyle
    @State private var textRedactMode: TextRedactMode
    @State private var spotlightDim: Int
    @State private var hasPointerTail: Bool = false

    init(canvasView: CanvasView) {
        self.canvasView = canvasView
        _fillOpacity = State(initialValue: Double(canvasView.fillOpacity))
        _fontSize = State(initialValue: Double(canvasView.fontSize))
        _arrowStyle = State(initialValue: canvasView.arrowStyle)
        _textRedactMode = State(initialValue: canvasView.textRedactMode)
        _spotlightDim = State(initialValue: canvasView.spotlightDimLevel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tool & Selection Style").font(.headline)

            HStack {
                Text("Fill Opacity").frame(width: 85, alignment: .leading)
                Slider(value: $fillOpacity, in: 0...1)
                    .onChange(of: fillOpacity) { _, val in
                        canvasView.fillOpacity = CGFloat(val)
                        canvasView.updateSelectedAnnotation {
                            $0.fillColor = CodableColor(nsColor: $0.strokeColor.nsColor.withAlphaComponent(CGFloat(val)))
                        }
                    }
            }

            HStack {
                Text("Font Size").frame(width: 85, alignment: .leading)
                Slider(value: $fontSize, in: 14...96, step: 1)
                    .onChange(of: fontSize) { _, val in
                        canvasView.fontSize = CGFloat(val)
                        canvasView.updateSelectedAnnotation { $0.fontSize = CGFloat(val) }
                    }
                Text("\(Int(fontSize))px")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }

            Picker("Arrow Style", selection: $arrowStyle) {
                Text("Straight").tag(ArrowStyle.straight)
                Text("Curved").tag(ArrowStyle.curved)
                Text("Elbow").tag(ArrowStyle.elbow)
            }
            .onChange(of: arrowStyle) { _, val in
                canvasView.arrowStyle = val
                canvasView.updateSelectedAnnotation { $0.arrowStyle = val }
            }

            Picker("Text Redact", selection: $textRedactMode) {
                Text("Blur Text").tag(TextRedactMode.blur)
                Text("Erase Text").tag(TextRedactMode.erase)
            }
            .pickerStyle(.segmented)
            .onChange(of: textRedactMode) { _, val in
                canvasView.textRedactMode = val
                canvasView.updateSelectedAnnotation { $0.textRedactMode = val }
            }

            Stepper("Spotlight Dim: \(spotlightDim * 10)%", value: $spotlightDim, in: 1...9)
                .onChange(of: spotlightDim) { _, val in
                    canvasView.spotlightDimLevel = val
                    canvasView.updateSelectedAnnotation { $0.spotlightDimLevel = val }
                }

            Toggle("Text Pointer Tail (selected text)", isOn: $hasPointerTail)
                .onChange(of: hasPointerTail) { _, on in
                    canvasView.updateSelectedAnnotation {
                        $0.hasPointerTail = on
                        if on && $0.tailTarget == nil {
                            $0.tailTarget = CGPoint(x: $0.rect.midX - 24, y: $0.rect.maxY + 28)
                        }
                    }
                }
        }
        .padding(14)
        .frame(width: 280)
    }
}
