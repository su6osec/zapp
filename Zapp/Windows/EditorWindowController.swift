import Cocoa
import SwiftUI
import Carbon.HIToolbox
import UniformTypeIdentifiers

final class EditorWindowController: NSWindowController, NSWindowDelegate, CanvasViewDelegate {
    private let documentID: UUID
    private let sourceAppName: String
    private var sourceFileURL: URL?
    private let canvasView: CanvasView

    // Primary tool strip (Redact merges Pixelate & Blur into one unified tool; Text handles labels & callout tails)
    private let toolbarTools: [EditorTool] = [
        .select, .arrow, .rectangle, .oval, .pen, .highlighter,
        .text, .stepCounter, .pixelate, .spotlight, .sliceCutout, .ruler, .magnifier
    ]
    private var toolButtons: [EditorTool: ToolbarIconButton] = [:]

    // Undo / Redo / Undo All group (stays hidden until changes exist on the document)
    private let undoRedoGroup = NSStackView()
    private let undoButton = ToolbarIconButton(symbolName: "arrow.uturn.backward", tooltip: "Undo (⌘Z)")
    private let redoButton = ToolbarIconButton(symbolName: "arrow.uturn.forward", tooltip: "Redo (⌘⇧Z)")
    private let undoAllButton = ToolbarPillButton(title: "Undo All", symbolName: "arrow.counterclockwise", isAccent: false, height: 24)
    private var undoObservers: [NSObjectProtocol] = []

    // Action CTAs
    private let frameButton = ToolbarPillButton(title: "Frame", symbolName: "photo.artframe", isAccent: false)

    // Contextual sub-toolbar
    private let colorWell = NSColorWell()
    private var swatchButtons: [(hex: String, btn: ColorSwatchButton)] = []
    private let presetColors: [(name: String, hex: String)] = [
        ("Red", "#FF3B30"),
        ("Orange", "#FF9500"),
        ("Yellow", "#FFCC00"),
        ("Green", "#34C759"),
        ("Blue", "#0A84FF"),
        ("White", "#FFFFFF")
    ]
    private let strokeSlider = NSSlider(value: 8.0, minValue: 2.0, maxValue: 28.0, target: nil, action: nil)
    private let strokeValueLabel = NSTextField(labelWithString: "8px")
    private let contextAreaStack = NSStackView()
    private let dimensionsLabel = NSTextField(labelWithString: "")

    // Status & Zoom bar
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
        let winW = max(1120, min(vf.width * 0.94, imgPtW + 160))
        let winH = max(640, min(vf.height * 0.88, imgPtH + 170))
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
        window.minSize = NSSize(width: 960, height: 520)
        window.backgroundColor = NSColor(calibratedWhite: 0.105, alpha: 1.0)

        super.init(window: window)
        window.delegate = self
        canvasView.delegate = self

        setupLayout(in: window)
        observeUndoNotifications(for: window)
        syncUndoRedoVisibility()
        syncFrameButtonState()
        syncColorSwatches()
        rebuildContextBar()
        window.makeFirstResponder(canvasView)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.canvasView)
            self.canvasView.zoomFitWindow()
            self.syncUndoRedoVisibility()
            self.saveHistorySnapshot()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        for obs in undoObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func appendOverlayImage(_ cgImage: CGImage) {
        canvasView.appendOverlayImage(cgImage)
    }

    // MARK: - Layout

    private func setupLayout(in window: NSWindow) {
        let root = NSView()
        root.wantsLayer = true

        // 1. Primary Top Toolbar (window can ONLY be dragged from this bar)
        let toolbar = EditorToolbarView()
        toolbar.material = .titlebar
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.zPosition = 20
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.spacing = 8
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false

        // Draggable Zapp logo
        let logoDragView = DraggableLogoView(canvasView: canvasView, sourceAppName: sourceAppName)
        logoDragView.translatesAutoresizingMaskIntoConstraints = false
        logoDragView.widthAnchor.constraint(equalToConstant: 28).isActive = true
        logoDragView.heightAnchor.constraint(equalToConstant: 28).isActive = true
        topRow.addArrangedSubview(logoDragView)

        topRow.addArrangedSubview(makeToolbarDivider())

        // Core Tool Strip inside a sleek pill container (permanently anchored so Undo/Redo never shifts tools)
        let toolStripBg = NSView()
        toolStripBg.wantsLayer = true
        toolStripBg.layer?.cornerRadius = 10
        toolStripBg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.24).cgColor
        toolStripBg.layer?.borderWidth = 1
        toolStripBg.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        toolStripBg.translatesAutoresizingMaskIntoConstraints = false

        let toolStack = NSStackView()
        toolStack.orientation = .horizontal
        toolStack.spacing = 3
        toolStack.alignment = .centerY
        toolStack.translatesAutoresizingMaskIntoConstraints = false

        for (idx, tool) in toolbarTools.enumerated() {
            let btn = ToolbarIconButton(symbolName: tool.symbolName, tooltip: tool.tooltip)
            btn.tag = idx
            btn.target = self
            btn.action = #selector(toolButtonClicked(_:))
            toolButtons[tool] = btn
            toolStack.addArrangedSubview(btn)
        }
        toolStripBg.addSubview(toolStack)
        NSLayoutConstraint.activate([
            toolStack.leadingAnchor.constraint(equalTo: toolStripBg.leadingAnchor, constant: 6),
            toolStack.trailingAnchor.constraint(equalTo: toolStripBg.trailingAnchor, constant: -6),
            toolStack.topAnchor.constraint(equalTo: toolStripBg.topAnchor, constant: 3),
            toolStack.bottomAnchor.constraint(equalTo: toolStripBg.bottomAnchor, constant: -3)
        ])
        topRow.addArrangedSubview(toolStripBg)

        let spacer = ToolbarDragSpacer()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        topRow.addArrangedSubview(spacer)

        // Undo / Redo / Undo All group placed after spacer so left tools never shift when edits begin
        undoButton.target = self
        undoButton.action = #selector(undoAction)
        redoButton.target = self
        redoButton.action = #selector(redoAction)
        undoAllButton.toolTip = "Undo All — Revert all annotations, crops, and frame changes back to original"
        undoAllButton.target = self
        undoAllButton.action = #selector(undoAllAction)
        undoRedoGroup.orientation = .horizontal
        undoRedoGroup.spacing = 4
        undoRedoGroup.alignment = .centerY
        undoRedoGroup.wantsLayer = true
        undoRedoGroup.layer?.cornerRadius = 10
        undoRedoGroup.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.04).cgColor
        undoRedoGroup.layer?.borderWidth = 1
        undoRedoGroup.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        undoRedoGroup.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        undoRedoGroup.addArrangedSubview(undoButton)
        undoRedoGroup.addArrangedSubview(redoButton)
        undoRedoGroup.addArrangedSubview(undoAllButton)
        undoRedoGroup.isHidden = true
        topRow.addArrangedSubview(undoRedoGroup)

        // Utility Actions grouped cleanly (OCR, Auto-Redact, Frame, Pin)
        let utilBg = NSView()
        utilBg.wantsLayer = true
        utilBg.layer?.cornerRadius = 10
        utilBg.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.04).cgColor
        utilBg.layer?.borderWidth = 1
        utilBg.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
        utilBg.translatesAutoresizingMaskIntoConstraints = false

        let ocrBtn = ToolbarIconButton(symbolName: "text.viewfinder", tooltip: "OCR & QR Code — Extract text or scan QR codes")
        ocrBtn.target = self
        ocrBtn.action = #selector(showOCRPopover(_:))

        let autoRedactBtn = ToolbarIconButton(symbolName: "eye.slash.fill", tooltip: "Auto-Redact Secrets — Automatically pixelate emails, API keys, tokens & IPs")
        autoRedactBtn.target = self
        autoRedactBtn.action = #selector(autoRedactSecrets)

        frameButton.toolTip = "Frame, Rounded Corners, Shadow & macOS Window Chrome"
        frameButton.target = self
        frameButton.action = #selector(showBackdropPopover(_:))

        let pinBtn = ToolbarIconButton(symbolName: "pin.fill", tooltip: "Pin Floating Window (⌘P) — Keep this screenshot always-on-top")
        pinBtn.target = self
        pinBtn.action = #selector(pinWindow)

        let utilStack = NSStackView(views: [ocrBtn, autoRedactBtn, frameButton, pinBtn])
        utilStack.orientation = .horizontal
        utilStack.spacing = 4
        utilStack.alignment = .centerY
        utilStack.translatesAutoresizingMaskIntoConstraints = false
        utilBg.addSubview(utilStack)
        NSLayoutConstraint.activate([
            utilStack.leadingAnchor.constraint(equalTo: utilBg.leadingAnchor, constant: 5),
            utilStack.trailingAnchor.constraint(equalTo: utilBg.trailingAnchor, constant: -5),
            utilStack.topAnchor.constraint(equalTo: utilBg.topAnchor, constant: 3),
            utilStack.bottomAnchor.constraint(equalTo: utilBg.bottomAnchor, constant: -3)
        ])
        topRow.addArrangedSubview(utilBg)

        // Primary CTAs (Copy & Save — immediately close preview window)
        let copyBtn = ToolbarPillButton(title: "Copy", symbolName: "doc.on.clipboard", isAccent: false)
        copyBtn.toolTip = "Copy & Close (⌘C) — Copy finished image to clipboard and dismiss window"
        copyBtn.target = self
        copyBtn.action = #selector(copyFullImageAction)
        topRow.addArrangedSubview(copyBtn)

        let saveBtn = ToolbarPillButton(title: "Save", symbolName: "square.and.arrow.down", isAccent: true)
        saveBtn.toolTip = "Save & Close (⌘S) — Save finished image to Save Folder and dismiss window"
        saveBtn.target = self
        saveBtn.action = #selector(saveAction)
        topRow.addArrangedSubview(saveBtn)

        toolbar.addSubview(topRow)

        let toolbarHairline = makeHorizontalHairline()
        toolbar.addSubview(toolbarHairline)

        // 2. Pro Contextual Sub-Toolbar (Quick colors, stroke, active tool options & selection actions)
        let subBar = NSView()
        subBar.wantsLayer = true
        subBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.145, alpha: 1.0).cgColor
        subBar.layer?.zPosition = 15
        subBar.translatesAutoresizingMaskIntoConstraints = false

        let subRow = NSStackView()
        subRow.orientation = .horizontal
        subRow.spacing = 6
        subRow.alignment = .centerY
        subRow.translatesAutoresizingMaskIntoConstraints = false

        // Quick color swatches + custom picker
        for (idx, item) in presetColors.enumerated() {
            let swatch = ColorSwatchButton(color: CodableColor(hex: item.hex).nsColor, tooltip: "\(item.name) Color")
            swatch.tag = idx
            swatch.target = self
            swatch.action = #selector(swatchClicked(_:))
            swatchButtons.append((item.hex, swatch))
            subRow.addArrangedSubview(swatch)
        }

        colorWell.color = canvasView.strokeColor
        colorWell.colorWellStyle = .minimal
        colorWell.toolTip = "Custom Color"
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 20).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 20).isActive = true
        subRow.addArrangedSubview(colorWell)

        subRow.addArrangedSubview(makeToolbarDivider(height: 16))

        // Stroke width compact control
        strokeSlider.target = self
        strokeSlider.action = #selector(strokeChanged)
        strokeSlider.controlSize = .mini
        strokeSlider.toolTip = "Stroke Thickness (2–28 px)"
        strokeSlider.translatesAutoresizingMaskIntoConstraints = false
        strokeSlider.widthAnchor.constraint(equalToConstant: 56).isActive = true
        subRow.addArrangedSubview(strokeSlider)

        strokeValueLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        strokeValueLabel.textColor = .secondaryLabelColor
        strokeValueLabel.translatesAutoresizingMaskIntoConstraints = false
        strokeValueLabel.widthAnchor.constraint(equalToConstant: 28).isActive = true
        subRow.addArrangedSubview(strokeValueLabel)

        subRow.addArrangedSubview(makeToolbarDivider(height: 16))

        // Dynamic context controls
        contextAreaStack.orientation = .horizontal
        contextAreaStack.spacing = 6
        contextAreaStack.alignment = .centerY
        contextAreaStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subRow.addArrangedSubview(contextAreaStack)

        let subSpacer = NSView()
        subSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        subRow.addArrangedSubview(subSpacer)

        dimensionsLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        dimensionsLabel.textColor = .secondaryLabelColor
        dimensionsLabel.alignment = .right
        dimensionsLabel.translatesAutoresizingMaskIntoConstraints = false
        subRow.addArrangedSubview(dimensionsLabel)

        let styleBtn = ToolbarIconButton(symbolName: "slider.horizontal.3", tooltip: "More Style Settings…", size: 22, symbolSize: 11.5)
        styleBtn.target = self
        styleBtn.action = #selector(showStylePopover(_:))
        subRow.addArrangedSubview(styleBtn)

        subBar.addSubview(subRow)
        let subHairline = makeHorizontalHairline()
        subBar.addSubview(subHairline)

        // 3. Canvas
        canvasView.translatesAutoresizingMaskIntoConstraints = false

        // 4. Bottom Status & Zoom Bar
        let statusBar = NSVisualEffectView()
        statusBar.material = .hudWindow
        statusBar.state = .active
        statusBar.wantsLayer = true
        statusBar.layer?.zPosition = 10
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        let statusHairline = makeHorizontalHairline()
        statusBar.addSubview(statusHairline)

        statusColorSwatch.wantsLayer = true
        statusColorSwatch.layer?.cornerRadius = 4
        statusColorSwatch.layer?.borderWidth = 1
        statusColorSwatch.layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor
        statusColorSwatch.translatesAutoresizingMaskIntoConstraints = false

        statusColorLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        statusColorLabel.textColor = .labelColor
        statusColorLabel.lineBreakMode = .byTruncatingTail
        statusColorLabel.translatesAutoresizingMaskIntoConstraints = false

        let zoomOutBtn = makeStatusBarChip(title: "−", tip: "Zoom Out (⌘-)", target: self, action: #selector(zoomOutClicked))
        let zoomFitBtn = makeStatusBarChip(title: "Fit", tip: "Fit to Window (⌘1)", target: self, action: #selector(zoomFitClicked))
        let zoom100Btn = makeStatusBarChip(title: "1:1", tip: "Actual Size 100% (⌘0)", target: self, action: #selector(zoom100Clicked))
        let zoomInBtn = makeStatusBarChip(title: "+", tip: "Zoom In (⌘+)", target: self, action: #selector(zoomInClicked))

        statusZoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        statusZoomLabel.textColor = .secondaryLabelColor
        statusZoomLabel.alignment = .center
        statusZoomLabel.translatesAutoresizingMaskIntoConstraints = false
        statusZoomLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true

        let zoomCapsule = NSView()
        zoomCapsule.wantsLayer = true
        zoomCapsule.layer?.cornerRadius = 11
        zoomCapsule.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        zoomCapsule.layer?.borderWidth = 1
        zoomCapsule.layer?.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor
        zoomCapsule.translatesAutoresizingMaskIntoConstraints = false

        let zoomStack = NSStackView(views: [zoomOutBtn, zoomFitBtn, statusZoomLabel, zoom100Btn, zoomInBtn])
        zoomStack.orientation = .horizontal
        zoomStack.spacing = 3
        zoomStack.alignment = .centerY
        zoomStack.translatesAutoresizingMaskIntoConstraints = false
        zoomCapsule.addSubview(zoomStack)
        NSLayoutConstraint.activate([
            zoomStack.leadingAnchor.constraint(equalTo: zoomCapsule.leadingAnchor, constant: 4),
            zoomStack.trailingAnchor.constraint(equalTo: zoomCapsule.trailingAnchor, constant: -4),
            zoomStack.topAnchor.constraint(equalTo: zoomCapsule.topAnchor, constant: 2),
            zoomStack.bottomAnchor.constraint(equalTo: zoomCapsule.bottomAnchor, constant: -2)
        ])

        let moreBtn = ToolbarPillButton(title: "More ▾", symbolName: nil, isAccent: false, height: 22)
        moreBtn.target = self
        moreBtn.action = #selector(showMoreMenu(_:))

        statusBar.addSubview(statusColorSwatch)
        statusBar.addSubview(statusColorLabel)
        statusBar.addSubview(zoomCapsule)
        statusBar.addSubview(moreBtn)

        root.addSubview(toolbar)
        root.addSubview(subBar)
        root.addSubview(canvasView)
        root.addSubview(statusBar)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 50),

            topRow.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 86), // clear traffic lights cleanly
            topRow.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -16),
            topRow.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),

            toolbarHairline.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            toolbarHairline.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            toolbarHairline.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            toolbarHairline.heightAnchor.constraint(equalToConstant: 1),

            subBar.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            subBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            subBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            subBar.heightAnchor.constraint(equalToConstant: 42),

            subRow.leadingAnchor.constraint(equalTo: subBar.leadingAnchor, constant: 16),
            subRow.trailingAnchor.constraint(equalTo: subBar.trailingAnchor, constant: -16),
            subRow.centerYAnchor.constraint(equalTo: subBar.centerYAnchor),

            subHairline.leadingAnchor.constraint(equalTo: subBar.leadingAnchor),
            subHairline.trailingAnchor.constraint(equalTo: subBar.trailingAnchor),
            subHairline.bottomAnchor.constraint(equalTo: subBar.bottomAnchor),
            subHairline.heightAnchor.constraint(equalToConstant: 1),

            canvasView.topAnchor.constraint(equalTo: subBar.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 34),

            statusHairline.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor),
            statusHairline.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor),
            statusHairline.topAnchor.constraint(equalTo: statusBar.topAnchor),
            statusHairline.heightAnchor.constraint(equalToConstant: 1),

            statusColorSwatch.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 16),
            statusColorSwatch.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusColorSwatch.widthAnchor.constraint(equalToConstant: 15),
            statusColorSwatch.heightAnchor.constraint(equalToConstant: 15),

            statusColorLabel.leadingAnchor.constraint(equalTo: statusColorSwatch.trailingAnchor, constant: 8),
            statusColorLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusColorLabel.trailingAnchor.constraint(lessThanOrEqualTo: zoomCapsule.leadingAnchor, constant: -14),

            moreBtn.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -16),
            moreBtn.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),

            zoomCapsule.trailingAnchor.constraint(equalTo: moreBtn.leadingAnchor, constant: -10),
            zoomCapsule.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor)
        ])

        window.contentView = root
        syncToolButtons()
    }

    // MARK: - Undo / Redo Observation

    private func observeUndoNotifications(for window: NSWindow) {
        guard let um = window.undoManager else { return }
        let names: [Notification.Name] = [
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerCheckpoint
        ]
        for name in names {
            let obs = NotificationCenter.default.addObserver(forName: name, object: um, queue: .main) { [weak self] _ in
                self?.syncUndoRedoVisibility()
            }
            undoObservers.append(obs)
        }
    }

    private func syncUndoRedoVisibility() {
        let canUndo = canvasView.canUndoDocument
        let canRedo = canvasView.canRedoDocument
        let hasHistory = canUndo || canRedo || canvasView.hasAnyDocumentChanges

        undoRedoGroup.isHidden = !hasHistory
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        undoAllButton.isEnabled = canvasView.hasAnyDocumentChanges

        let undoName = canvasView.undoActionTitle
        let redoName = canvasView.redoActionTitle
        undoButton.toolTip = undoName.isEmpty ? "Undo (⌘Z)" : "Undo \(undoName) (⌘Z)"
        redoButton.toolTip = redoName.isEmpty ? "Redo (⌘⇧Z)" : "Redo \(redoName) (⌘⇧Z)"
    }

    // MARK: - CanvasViewDelegate

    func canvasViewDidUpdateInspector(_ canvas: CanvasView, pixelColor: PixelColorInfo?, cursorPos: CGPoint, zoom: CGFloat, selectionRect: CGRect?) {
        statusZoomLabel.stringValue = "\(Int(round(zoom * 100)))%"
        dimensionsLabel.stringValue = "\(Int(canvasView.canvasSize.width)) × \(Int(canvasView.canvasSize.height)) px"
        var parts: [String] = []
        if let px = pixelColor {
            statusColorSwatch.layer?.backgroundColor = px.nsColor.cgColor
            parts.append("\(px.hexWithHash)")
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
        syncToolButtons()
        syncUndoRedoVisibility()
        syncFrameButtonState()
        if let ann = selectedAnnotation {
            colorWell.color = ann.strokeColor.nsColor
            strokeSlider.doubleValue = Double(ann.strokeWidth)
            strokeValueLabel.stringValue = "\(Int(round(ann.strokeWidth)))px"
            syncColorSwatches(matching: ann.strokeColor.nsColor)
        }
        rebuildContextBar()
    }

    func canvasViewDidChangeDocument(_ canvas: CanvasView) {
        syncUndoRedoVisibility()
        syncFrameButtonState()
        dimensionsLabel.stringValue = "\(Int(canvasView.canvasSize.width)) × \(Int(canvasView.canvasSize.height)) px"
        rebuildContextBar()
        saveHistorySnapshot()
    }

    private func syncToolButtons() {
        for (tool, btn) in toolButtons {
            let active: Bool
            if tool == .pixelate {
                active = (canvasView.currentTool == .pixelate || canvasView.currentTool == .blur)
            } else {
                active = (tool == canvasView.currentTool)
            }
            btn.isToolActive = active
        }
    }

    private func syncFrameButtonState() {
        let on = canvasView.backdrop.enabled || canvasView.backdrop.showWindowChrome
        frameButton.isToolHighlighted = on
    }

    private func syncColorSwatches(matching color: NSColor? = nil) {
        let target = (color ?? canvasView.strokeColor).usingColorSpace(.sRGB) ?? canvasView.strokeColor
        for (hex, btn) in swatchButtons {
            let c = CodableColor(hex: hex).nsColor
            let dist = abs(c.redComponent - target.redComponent) + abs(c.greenComponent - target.greenComponent) + abs(c.blueComponent - target.blueComponent)
            btn.isSelectedSwatch = dist < 0.08
        }
    }

    // MARK: - Dynamic Contextual Bar

    private func rebuildContextBar() {
        for view in contextAreaStack.arrangedSubviews {
            contextAreaStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        dimensionsLabel.stringValue = "\(Int(canvasView.canvasSize.width)) × \(Int(canvasView.canvasSize.height)) px"
        let selAnn = canvasView.selectedAnnotation
        let activeTool = canvasView.currentTool

        // 1. Active crop/raster selection actions take top priority cleanly
        if let sel = canvasView.rasterSelection, sel.width >= 4, sel.height >= 4 {
            let cropBtn = ToolbarPillButton(title: "Crop ↵", symbolName: "crop", isAccent: true, height: 23)
            cropBtn.target = self
            cropBtn.action = #selector(ctxCropSelection)

            let copySelBtn = ToolbarPillButton(title: "Copy", symbolName: "doc.on.clipboard", isAccent: false, height: 23)
            copySelBtn.target = self
            copySelBtn.action = #selector(ctxCopySelection)

            let pixSelBtn = ToolbarPillButton(title: "Pixelate", symbolName: "checkerboard.rectangle", isAccent: false, height: 23)
            pixSelBtn.target = self
            pixSelBtn.action = #selector(ctxPixelateSelection)

            let blurSelBtn = ToolbarPillButton(title: "Blur", symbolName: "eye.slash", isAccent: false, height: 23)
            blurSelBtn.target = self
            blurSelBtn.action = #selector(ctxBlurSelection)

            let eraseBtn = ToolbarPillButton(title: "Erase Object", symbolName: "wand.and.stars", isAccent: false, height: 23)
            eraseBtn.toolTip = "Content-aware object removal (Delete / Backspace)"
            eraseBtn.target = self
            eraseBtn.action = #selector(ctxEraseSelection)

            let padBtn = ToolbarPillButton(title: "+Pad", symbolName: nil, isAccent: false, height: 23)
            padBtn.target = self
            padBtn.action = #selector(addPaddingClicked)

            let clearBtn = ToolbarPillButton(title: "Clear", symbolName: nil, isAccent: false, height: 23)
            clearBtn.target = self
            clearBtn.action = #selector(ctxClearSelection)

            for v in [cropBtn, copySelBtn, pixSelBtn, blurSelBtn, eraseBtn, padBtn, clearBtn] {
                contextAreaStack.addArrangedSubview(v)
            }
            return
        }

        // 2. Unified Redact controls (Pixelate / Blur)
        if activeTool == .pixelate || activeTool == .blur || selAnn?.kind == .pixelate || selAnn?.kind == .blur {
            let isBlur = selAnn != nil ? (selAnn?.kind == .blur) : canvasView.redactUseBlur
            let seg = NSSegmentedControl(labels: ["Pixelate", "Blur"], trackingMode: .selectOne, target: self, action: #selector(ctxRedactModeChanged(_:)))
            seg.selectedSegment = isBlur ? 1 : 0
            seg.controlSize = .small

            let label = makeContextLabel("Strength:")
            let currentScale = Double(selAnn?.redactionScale ?? canvasView.redactionScale)
            let slider = NSSlider(value: currentScale, minValue: 6, maxValue: 34, target: self, action: #selector(ctxRedactionScaleChanged(_:)))
            slider.controlSize = .mini
            slider.translatesAutoresizingMaskIntoConstraints = false
            slider.widthAnchor.constraint(equalToConstant: 82).isActive = true

            let autoBtn = ToolbarPillButton(title: "Auto-Redact Secrets", symbolName: "eye.slash.fill", isAccent: false, height: 23)
            autoBtn.target = self
            autoBtn.action = #selector(autoRedactSecrets)

            for v in [seg, label, slider, autoBtn] {
                contextAreaStack.addArrangedSubview(v)
            }
            return
        }

        // 3. Arrow controls
        if activeTool == .arrow || selAnn?.kind == .arrow {
            let curStyle = selAnn?.arrowStyle ?? canvasView.arrowStyle
            let seg = NSSegmentedControl(labels: ["Straight", "Curved", "Elbow"], trackingMode: .selectOne, target: self, action: #selector(ctxArrowStyleChanged(_:)))
            seg.controlSize = .small
            seg.selectedSegment = curStyle == .straight ? 0 : (curStyle == .curved ? 1 : 2)

            let dblOn = selAnn?.isDoubleHeaded ?? canvasView.arrowDoubleHeaded
            let dbl = ToolbarPillButton(
                title: "2-Head",
                symbolName: "arrow.left.and.right",
                isAccent: dblOn,
                height: 23
            )
            dbl.toolTip = "Toggle double-headed arrow (applies to selected or new arrows)"
            dbl.target = self
            dbl.action = #selector(ctxToggleDoubleArrow)

            let hint = makeContextLabel("Hold ⇧ to snap 45°")
            for v in [seg, dbl, hint] { contextAreaStack.addArrangedSubview(v) }
            return
        }

        // 4. Text / Callout controls
        if activeTool == .text || activeTool == .callout || selAnn?.kind == .text || selAnn?.kind == .callout {
            let curFont = Double(selAnn?.fontSize ?? canvasView.fontSize)
            let fontLbl = makeContextLabel("Size \(Int(round(curFont)))px:")
            let fontSlider = NSSlider(value: curFont, minValue: 16, maxValue: 84, target: self, action: #selector(ctxFontSizeChanged(_:)))
            fontSlider.controlSize = .mini
            fontSlider.translatesAutoresizingMaskIntoConstraints = false
            fontSlider.widthAnchor.constraint(equalToConstant: 80).isActive = true

            let pillOn = selAnn.map { $0.fillColor.a > 0.05 } ?? canvasView.textPillEnabled
            let pillBtn = ToolbarPillButton(title: "Pill BG", symbolName: "rectangle.fill", isAccent: pillOn, height: 23)
            pillBtn.toolTip = "Toggle rounded background pill behind text"
            pillBtn.target = self
            pillBtn.action = #selector(ctxToggleTextPill)

            let tailOn = selAnn?.hasPointerTail ?? canvasView.textHasPointerTail
            let tailBtn = ToolbarPillButton(title: "Pointer Tail", symbolName: "bubble.left.fill", isAccent: tailOn, height: 23)
            tailBtn.toolTip = "Add/remove draggable callout pointer tail"
            tailBtn.target = self
            tailBtn.action = #selector(ctxToggleTextTail)

            for v in [fontLbl, fontSlider, pillBtn, tailBtn] { contextAreaStack.addArrangedSubview(v) }
            return
        }

        // 5. Rectangle / Oval controls
        if activeTool == .rectangle || activeTool == .oval || selAnn?.kind == .rectangle || selAnn?.kind == .oval {
            let curAlpha = selAnn?.fillColor.a ?? canvasView.fillOpacity
            let seg = NSSegmentedControl(labels: ["Outline", "Tint Fill", "Solid Fill"], trackingMode: .selectOne, target: self, action: #selector(ctxShapeFillChanged(_:)))
            seg.controlSize = .small
            seg.selectedSegment = curAlpha < 0.05 ? 0 : (curAlpha < 0.55 ? 1 : 2)
            let hint = makeContextLabel("Hold ⇧ for 1:1")
            for v in [seg, hint] { contextAreaStack.addArrangedSubview(v) }
            return
        }

        // 6. Highlighter / Pen controls
        if activeTool == .highlighter || selAnn?.kind == .highlighter {
            let cap = selAnn?.highlighterCap ?? canvasView.highlighterCap
            let seg = NSSegmentedControl(labels: ["Round Cap", "Square Cap"], trackingMode: .selectOne, target: self, action: #selector(ctxHighlighterCapChanged(_:)))
            seg.controlSize = .small
            seg.selectedSegment = cap == .round ? 0 : 1
            let hint = makeContextLabel("Hold ⇧ for straight highlight")
            for v in [seg, hint] { contextAreaStack.addArrangedSubview(v) }
            return
        }

        if activeTool == .pen || selAnn?.kind == .pen {
            let varWidth = selAnn?.penVariableWidth ?? canvasView.penVariableWidth
            let btn = ToolbarPillButton(title: "Tapered Ink", symbolName: "scribble.variable", isAccent: varWidth, height: 23)
            btn.target = self
            btn.action = #selector(ctxTogglePenTaper)
            contextAreaStack.addArrangedSubview(btn)
            return
        }

        // 7. Step Counter controls
        if activeTool == .stepCounter {
            let lbl = makeContextLabel("Next badge: #\(canvasView.stepCounterNext)")
            let resetBtn = ToolbarPillButton(title: "Reset #1", symbolName: "arrow.counterclockwise", isAccent: false, height: 23)
            resetBtn.target = self
            resetBtn.action = #selector(ctxResetSteps)
            contextAreaStack.addArrangedSubview(lbl)
            contextAreaStack.addArrangedSubview(resetBtn)
            return
        }

        // 8. Spotlight controls
        if activeTool == .spotlight || selAnn?.kind == .spotlight {
            let dim = selAnn?.spotlightDimLevel ?? canvasView.spotlightDimLevel
            let lbl = makeContextLabel("Background Dim:")
            let seg = NSSegmentedControl(labels: ["40%", "60%", "80%"], trackingMode: .selectOne, target: self, action: #selector(ctxSpotlightDimChanged(_:)))
            seg.controlSize = .small
            seg.selectedSegment = dim <= 4 ? 0 : (dim <= 6 ? 1 : 2)
            contextAreaStack.addArrangedSubview(lbl)
            contextAreaStack.addArrangedSubview(seg)
            return
        }

        // 9. Magnifier controls
        if activeTool == .magnifier || selAnn?.kind == .magnifier {
            let mag = selAnn?.magnification ?? canvasView.magnifierZoom
            let lbl = makeContextLabel("Lens Zoom:")
            let seg = NSSegmentedControl(labels: ["1.5×", "2.2×", "3.0×"], trackingMode: .selectOne, target: self, action: #selector(ctxMagnifierChanged(_:)))
            seg.controlSize = .small
            seg.selectedSegment = mag < 1.85 ? 0 : (mag < 2.6 ? 1 : 2)
            contextAreaStack.addArrangedSubview(lbl)
            contextAreaStack.addArrangedSubview(seg)
            return
        }

        // 10. Select (without selection) & Slice hints
        if activeTool == .select {
            contextAreaStack.addArrangedSubview(makeContextLabel("Drag to crop, copy, or redact region  •  ⌘-click for smart UI box"))
            return
        }
        if activeTool == .sliceCutout {
            let dirSeg = NSSegmentedControl(
                labels: ["Cut Area", "Horiz Band", "Vert Band"],
                trackingMode: .selectOne,
                target: self,
                action: #selector(ctxSliceDirectionChanged(_:))
            )
            dirSeg.controlSize = .small
            dirSeg.selectedSegment = canvasView.sliceDirection == .area ? 0 : (canvasView.sliceDirection == .horizontal ? 1 : 2)
            contextAreaStack.addArrangedSubview(dirSeg)

            if canvasView.sliceDirection != .area {
                let seamSeg = NSSegmentedControl(
                    labels: ["Clean Join", "Torn Seam"],
                    trackingMode: .selectOne,
                    target: self,
                    action: #selector(ctxSliceSeamChanged(_:))
                )
                seamSeg.controlSize = .small
                seamSeg.selectedSegment = canvasView.sliceSeamlessJoin ? 0 : 1
                contextAreaStack.addArrangedSubview(seamSeg)
            }

            if canvasView.hasActiveSliceSelection {
                let cutBtn = ToolbarPillButton(title: "Cut ↵", symbolName: "scissors", isAccent: true, height: 23)
                cutBtn.toolTip = "Cut selected region now (Return / Delete / Double-click)"
                cutBtn.target = self
                cutBtn.action = #selector(ctxCommitSliceCutout)

                let clearBtn = ToolbarPillButton(title: "Clear", symbolName: nil, isAccent: false, height: 23)
                clearBtn.toolTip = "Clear cut selection (Esc)"
                clearBtn.target = self
                clearBtn.action = #selector(ctxClearSliceSelection)

                contextAreaStack.addArrangedSubview(cutBtn)
                contextAreaStack.addArrangedSubview(clearBtn)
            } else {
                contextAreaStack.addArrangedSubview(makeContextLabel("Drag to select any area, adjust handles, then Cut"))
            }
            return
        }
        if activeTool == .ruler {
            contextAreaStack.addArrangedSubview(makeContextLabel("Hover UI boundaries to measure px • ⇧: Outer bounds • Click to imprint • ⌘↩: Convert to 2-Head Arrow"))
            return
        }

        // 11. Idle / Nothing selected — 1-click Beautify & Window Chrome strip
        let bgLbl = makeContextLabel("Backdrop:")
        let noBgBtn = ToolbarPillButton(title: "None", symbolName: nil, isAccent: !canvasView.backdrop.enabled, height: 22)
        noBgBtn.toolTip = "Transparent / Plain screenshot with rounded corners & shadow"
        noBgBtn.tag = -1
        noBgBtn.target = self
        noBgBtn.action = #selector(ctxQuickBackdropClicked(_:))

        contextAreaStack.addArrangedSubview(bgLbl)
        contextAreaStack.addArrangedSubview(noBgBtn)

        for idx in 0..<min(4, BackdropRenderer.presets.count) {
            let p = BackdropRenderer.presets[idx]
            let gradBtn = ColorSwatchButton(color: CodableColor(hex: p.mid).nsColor, tooltip: "Apply \(p.name) Backdrop")
            gradBtn.tag = idx
            gradBtn.isSelectedSwatch = canvasView.backdrop.enabled && canvasView.backdrop.gradientStart == CodableColor(hex: p.start)
            gradBtn.target = self
            gradBtn.action = #selector(ctxQuickBackdropClicked(_:))
            contextAreaStack.addArrangedSubview(gradBtn)
        }

        if canvasView.backdrop.enabled {
            let ratioSeg = NSSegmentedControl(
                labels: BackdropAspectRatio.allCases.map(\.label),
                trackingMode: .selectOne,
                target: self,
                action: #selector(ctxBackdropAspectChanged(_:))
            )
            ratioSeg.controlSize = .small
            ratioSeg.toolTip = "Output Canvas Aspect Ratio (Social / Slides / Free)"
            ratioSeg.selectedSegment = BackdropAspectRatio.allCases.firstIndex(of: canvasView.backdrop.aspectRatio) ?? 0
            contextAreaStack.addArrangedSubview(ratioSeg)
        }

        let chromeBtn = ToolbarPillButton(
            title: "Chrome ●●●",
            symbolName: "macwindow",
            isAccent: canvasView.backdrop.showWindowChrome,
            height: 22
        )
        chromeBtn.toolTip = "Toggle macOS Window Titlebar around screenshot"
        chromeBtn.target = self
        chromeBtn.action = #selector(ctxToggleWindowChrome)

        let bordersBtn = ToolbarPillButton(title: "Borders & Size…", symbolName: "slider.horizontal.3", isAccent: false, height: 22)
        bordersBtn.target = self
        bordersBtn.action = #selector(showBackdropPopover(_:))

        contextAreaStack.addArrangedSubview(chromeBtn)
        contextAreaStack.addArrangedSubview(bordersBtn)
    }

    private func makeContextLabel(_ text: String) -> NSTextField {
        let tf = NSTextField(labelWithString: text)
        tf.font = .systemFont(ofSize: 11.5, weight: .medium)
        tf.textColor = .secondaryLabelColor
        tf.lineBreakMode = .byTruncatingTail
        return tf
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
        if clicked == .pixelate {
            if canvasView.currentTool == .pixelate || canvasView.currentTool == .blur {
                canvasView.currentTool = nil
            } else {
                canvasView.currentTool = canvasView.redactUseBlur ? .blur : .pixelate
            }
        } else {
            canvasView.currentTool = (canvasView.currentTool == clicked) ? nil : clicked
        }
        syncToolButtons()
        rebuildContextBar()
    }

    @objc func undo(_ sender: Any?) { undoAction() }
    @objc func redo(_ sender: Any?) { redoAction() }

    @objc private func undoAction() {
        canvasView.performUndo()
        DispatchQueue.main.async { [weak self] in
            self?.syncUndoRedoVisibility()
            self?.syncToolButtons()
            self?.syncFrameButtonState()
            self?.rebuildContextBar()
        }
    }

    @objc private func redoAction() {
        canvasView.performRedo()
        DispatchQueue.main.async { [weak self] in
            self?.syncUndoRedoVisibility()
            self?.syncToolButtons()
            self?.syncFrameButtonState()
            self?.rebuildContextBar()
        }
    }

    @objc private func undoAllAction() {
        canvasView.resetToOriginalAll()
        DispatchQueue.main.async { [weak self] in
            self?.syncUndoRedoVisibility()
            self?.syncToolButtons()
            self?.syncFrameButtonState()
            self?.rebuildContextBar()
        }
    }

    @objc private func swatchClicked(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < presetColors.count else { return }
        let col = CodableColor(hex: presetColors[sender.tag].hex).nsColor
        colorWell.color = col
        canvasView.strokeColor = col
        canvasView.updateSelectedAnnotation {
            $0.strokeColor = CodableColor(nsColor: col)
            if $0.kind == .text && $0.fillColor.a > 0.05 {
                $0.fillColor = CanvasView.contrastPillColor(for: col)
            }
        }
        syncColorSwatches(matching: col)
    }

    @objc private func colorChanged() {
        let col = colorWell.color
        canvasView.strokeColor = col
        canvasView.updateSelectedAnnotation {
            $0.strokeColor = CodableColor(nsColor: col)
            if $0.kind == .text && $0.fillColor.a > 0.05 {
                $0.fillColor = CanvasView.contrastPillColor(for: col)
            }
        }
        syncColorSwatches(matching: col)
    }

    @objc private func strokeChanged() {
        let w = CGFloat(strokeSlider.doubleValue)
        strokeValueLabel.stringValue = "\(Int(round(w)))px"
        canvasView.strokeWidth = w
        canvasView.updateSelectedAnnotation { $0.strokeWidth = w }
    }

    // Contextual sub-bar handlers
    @objc private func ctxCropSelection() { canvasView.applyCropToSelection() }
    @objc private func ctxCopySelection() { _ = canvasView.copySelectedOrImage() }
    @objc private func ctxPixelateSelection() { canvasView.applyRedactToSelection(useBlur: false) }
    @objc private func ctxBlurSelection() { canvasView.applyRedactToSelection(useBlur: true) }
    @objc private func ctxEraseSelection() { canvasView.eraseRasterSelectionObject() }
    @objc private func ctxClearSelection() { canvasView.clearRasterSelection() }
    @objc private func ctxResetSteps() { canvasView.resetStepCounter() }

    @objc private func ctxSliceDirectionChanged(_ sender: NSSegmentedControl) {
        canvasView.sliceDirection = sender.selectedSegment == 0 ? .area : (sender.selectedSegment == 1 ? .horizontal : .vertical)
        rebuildContextBar()
    }

    @objc private func ctxSliceSeamChanged(_ sender: NSSegmentedControl) {
        canvasView.sliceSeamlessJoin = (sender.selectedSegment == 0)
    }

    @objc private func ctxCommitSliceCutout() {
        canvasView.commitSliceCutout()
    }

    @objc private func ctxClearSliceSelection() {
        canvasView.clearSliceSelection()
    }

    @objc private func ctxRedactModeChanged(_ sender: NSSegmentedControl) {
        let useBlur = (sender.selectedSegment == 1)
        canvasView.redactUseBlur = useBlur
        if canvasView.selectedAnnotation?.kind == .pixelate || canvasView.selectedAnnotation?.kind == .blur {
            canvasView.updateSelectedAnnotation { $0.kind = useBlur ? .blur : .pixelate }
        }
        if canvasView.currentTool == .pixelate || canvasView.currentTool == .blur {
            canvasView.currentTool = useBlur ? .blur : .pixelate
        }
        syncToolButtons()
        rebuildContextBar()
    }

    @objc private func ctxRedactionScaleChanged(_ sender: NSSlider) {
        let s = CGFloat(sender.doubleValue)
        canvasView.redactionScale = s
        canvasView.updateSelectedAnnotation { $0.redactionScale = s }
    }

    @objc private func ctxArrowStyleChanged(_ sender: NSSegmentedControl) {
        let style: ArrowStyle = sender.selectedSegment == 0 ? .straight : (sender.selectedSegment == 1 ? .curved : .elbow)
        canvasView.arrowStyle = style
        canvasView.updateSelectedAnnotation { $0.arrowStyle = style }
    }

    @objc private func ctxToggleDoubleArrow() {
        let nextVal = !(canvasView.selectedAnnotation?.isDoubleHeaded ?? canvasView.arrowDoubleHeaded)
        canvasView.arrowDoubleHeaded = nextVal
        canvasView.updateSelectedAnnotation { $0.isDoubleHeaded = nextVal }
        rebuildContextBar()
    }

    @objc private func ctxFontSizeChanged(_ sender: NSSlider) {
        let sz = CGFloat(sender.doubleValue)
        canvasView.fontSize = sz
        canvasView.updateSelectedAnnotation {
            $0.fontSize = sz
            if $0.kind == .text || $0.kind == .callout || $0.kind == .keycap {
                $0.rect.size = CanvasView.fittedTextRectSize(text: $0.text, fontSize: sz, kind: $0.kind)
            }
        }
    }

    @objc private func ctxToggleTextPill() {
        canvasView.finishInlineTextEditing()
        let currentOn = canvasView.selectedAnnotation.map { $0.fillColor.a > 0.05 } ?? canvasView.textPillEnabled
        let nextOn = !currentOn
        canvasView.textPillEnabled = nextOn
        canvasView.updateSelectedAnnotation {
            let stroke = $0.strokeColor.nsColor
            $0.fillColor = nextOn
                ? CanvasView.contrastPillColor(for: stroke)
                : CodableColor(r: 0, g: 0, b: 0, a: 0)
        }
        rebuildContextBar()
    }

    @objc private func ctxToggleTextTail() {
        canvasView.finishInlineTextEditing()
        let currentOn = canvasView.selectedAnnotation?.hasPointerTail ?? canvasView.textHasPointerTail
        let nextOn = !currentOn
        canvasView.textHasPointerTail = nextOn
        canvasView.updateSelectedAnnotation {
            $0.hasPointerTail = nextOn
            if nextOn && $0.tailTarget == nil {
                $0.tailTarget = CGPoint(x: $0.rect.midX - 24, y: $0.rect.maxY + 28)
            }
        }
        rebuildContextBar()
    }

    @objc private func ctxBackdropAspectChanged(_ sender: NSSegmentedControl) {
        let all = BackdropAspectRatio.allCases
        guard sender.selectedSegment >= 0, sender.selectedSegment < all.count else { return }
        var next = canvasView.backdrop
        next.aspectRatio = all[sender.selectedSegment]
        canvasView.applyBackdrop(next, undoActionName: "Backdrop Aspect")
    }

    @objc private func ctxShapeFillChanged(_ sender: NSSegmentedControl) {
        let alpha: CGFloat = sender.selectedSegment == 0 ? 0.0 : (sender.selectedSegment == 1 ? 0.18 : 0.85)
        canvasView.fillOpacity = alpha
        canvasView.updateSelectedAnnotation {
            $0.fillColor = CodableColor(nsColor: $0.strokeColor.nsColor.withAlphaComponent(alpha))
        }
    }

    @objc private func ctxHighlighterCapChanged(_ sender: NSSegmentedControl) {
        let cap: HighlighterCapStyle = sender.selectedSegment == 0 ? .round : .square
        canvasView.highlighterCap = cap
        canvasView.updateSelectedAnnotation { $0.highlighterCap = cap }
    }

    @objc private func ctxTogglePenTaper() {
        canvasView.penVariableWidth.toggle()
        canvasView.updateSelectedAnnotation { $0.penVariableWidth.toggle() }
        rebuildContextBar()
    }

    @objc private func ctxSpotlightDimChanged(_ sender: NSSegmentedControl) {
        let level = sender.selectedSegment == 0 ? 4 : (sender.selectedSegment == 1 ? 6 : 8)
        canvasView.spotlightDimLevel = level
        canvasView.updateSelectedAnnotation { $0.spotlightDimLevel = level }
    }

    @objc private func ctxMagnifierChanged(_ sender: NSSegmentedControl) {
        let z: CGFloat = sender.selectedSegment == 0 ? 1.5 : (sender.selectedSegment == 1 ? 2.2 : 3.0)
        canvasView.magnifierZoom = z
        canvasView.updateSelectedAnnotation { $0.magnification = z }
    }

    @objc private func ctxQuickBackdropClicked(_ sender: NSButton) {
        canvasView.applyQuickBackdropPreset(index: sender.tag >= 0 ? sender.tag : nil)
        syncFrameButtonState()
        rebuildContextBar()
    }

    @objc private func ctxToggleWindowChrome() {
        var next = canvasView.backdrop
        next.showWindowChrome.toggle()
        if next.windowChromeTitle.isEmpty {
            next.windowChromeTitle = sourceAppName
        }
        canvasView.applyBackdrop(next, undoActionName: "Toggle Window Chrome")
        syncFrameButtonState()
        rebuildContextBar()
    }

    @objc private func zoomOutClicked() { canvasView.zoomStep(factor: 0.8) }
    @objc private func zoomInClicked() { canvasView.zoomStep(factor: 1.25) }
    @objc private func zoomFitClicked() { canvasView.zoomFitWindow() }
    @objc private func zoom100Clicked() { canvasView.zoom100Percent() }

    @objc private func addPaddingClicked() {
        canvasView.addPaddingAroundSelection(16)
    }

    @objc func copy(_ sender: Any?) { copyFullImageAction() }
    @objc func paste(_ sender: Any?) { pasteAction() }

    @discardableResult
    private func performCopyToClipboard(closeAfter: Bool) -> Bool {
        let img = canvasView.compositeRasterSelectionImage() ?? canvasView.compositeFinalImage()
        guard let img else { return false }
        ExportManager.copyToClipboard(cgImage: img)
        saveHistorySnapshot()
        NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
        ToastHUD.shared.show(message: "Copied to Clipboard", subtitle: closeAfter ? "Ready to paste (⌘V)" : nil)
        if closeAfter {
            window?.close()
        }
        return true
    }

    private func performSaveToDisk(closeAfter: Bool) {
        guard let img = canvasView.compositeFinalImage() else { return }
        do {
            let url = try ExportManager.saveToDefaultFolder(cgImage: img, sourceAppName: sourceAppName, overrideFileURL: sourceFileURL)
            saveHistorySnapshot()
            NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
            ToastHUD.shared.show(message: "Saved", subtitle: url.lastPathComponent)
            if closeAfter {
                window?.close()
            }
        } catch {
            ToastHUD.shared.show(message: "Save Failed", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
        }
    }

    @objc func copyFullImageAction() {
        performCopyToClipboard(closeAfter: true)
    }

    @objc func copyKeepOpenAction() {
        performCopyToClipboard(closeAfter: false)
    }

    @objc func copyAction() {
        performCopyToClipboard(closeAfter: true)
    }

    @objc func pasteAction() {
        canvasView.pasteFromClipboardOrCopied()
    }

    @objc func saveAction() {
        performSaveToDisk(closeAfter: true)
    }

    @objc func saveAsAction() {
        guard let img = canvasView.compositeFinalImage() else { return }
        ExportManager.saveWithPanel(cgImage: img, sourceAppName: sourceAppName, parentWindow: window)
    }

    @objc func rotateCW() { canvasView.rotate90(clockwise: true) }
    @objc func rotateCCW() { canvasView.rotate90(clockwise: false) }
    @objc func flipHorizontal() { canvasView.flipImage(horizontal: true) }
    @objc func flipVertical() { canvasView.flipImage(horizontal: false) }
    @objc func resetCropAction() { canvasView.resetCrop() }
    @objc func rasterizeAction() { canvasView.rasterizeAnnotations() }
    @objc func clearAnnotationsAction() { canvasView.clearAllAnnotations() }

    @objc func copyAllOCRText() {
        guard let cg = canvasView.compositeFinalImage() else { return }
        Task {
            if let res = try? await VisionEngine.recognizeTextAndBarcodes(in: cg) {
                await MainActor.run {
                    if res.formattedText.isEmpty {
                        ToastHUD.shared.show(message: "No Text Detected", symbol: "text.viewfinder")
                    } else {
                        ExportManager.copyTextToClipboard(res.formattedText)
                        ToastHUD.shared.show(message: "Copied OCR Text", symbol: "doc.on.clipboard")
                    }
                }
            }
        }
    }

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
        menu.addItem(withTitle: "Copy OCR Text to Clipboard", action: #selector(copyAllOCRText), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Lift Foreground Subject (⌘⇧B)", action: #selector(liftSubject), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Auto-Trim Whitespace (⌘⇧T)", action: #selector(autoTrimWhitespaceAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Add Capture Overlay…", action: #selector(addCaptureOverlay), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Rotate 90° Clockwise", action: #selector(rotateCW), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Rotate 90° Counter-Clockwise", action: #selector(rotateCCW), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Flip Horizontal", action: #selector(flipHorizontal), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Flip Vertical", action: #selector(flipVertical), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Resize Image…", action: #selector(showResizeFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Reset Crop", action: #selector(resetCropAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Rasterize Annotations (⌘⇧R)", action: #selector(rasterizeAction), keyEquivalent: "").target = self
        let clearItem = NSMenuItem(title: "Clear All Annotations", action: #selector(clearAnnotationsAction), keyEquivalent: "")
        clearItem.target = self
        clearItem.isEnabled = canvasView.hasAnnotations
        menu.addItem(clearItem)
        let undoAllItem = NSMenuItem(title: "Undo All (Revert to Original)", action: #selector(undoAllAction), keyEquivalent: "")
        undoAllItem.target = self
        undoAllItem.isEnabled = canvasView.hasAnyDocumentChanges
        menu.addItem(undoAllItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy & Keep Open (⌘⇧C)", action: #selector(copyKeepOpenAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Save As… (⌘⇧S)", action: #selector(saveAsAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Print… (⌘⇧P)", action: #selector(printAction), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func showResizeFromMenu() {
        showResizePopover(frameButton)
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

    // MARK: - Popovers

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
            onChange: { [weak self] newConfig, actionName in
                self?.canvasView.applyBackdrop(newConfig, undoActionName: actionName)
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
        if let pop = activePopover, pop.isShown {
            pop.close()
            activePopover = nil
            return
        }
        if canvasView.hasActiveSliceSelection {
            canvasView.clearSliceSelection()
            return
        }
        switch AppSettings.shared.escBehavior {
        case .close:
            window?.close()
        case .copyAndClose:
            performCopyToClipboard(closeAfter: true)
        case .saveAndClose:
            performSaveToDisk(closeAfter: true)
        case .copySaveAndClose:
            performCopyToClipboard(closeAfter: false)
            performSaveToDisk(closeAfter: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        saveHistorySnapshot()
        CaptureEngine.shared.unregisterEditor(self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder is NSTextView {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags
        if flags.contains(.command), let ch = event.charactersIgnoringModifiers?.lowercased() {
            switch ch {
            case "c":
                if flags.contains(.shift) { copyKeepOpenAction() }
                else { copyFullImageAction() }
                return true
            case "s":
                if flags.contains(.shift) { saveAsAction() }
                else { saveAction() }
                return true
            case "p":
                if flags.contains(.shift) { printAction() }
                else { pinWindow() }
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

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
            if flags.contains(.shift) && event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyKeepOpenAction()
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
            case "c": copyFullImageAction(); return
            case "v": pasteAction(); return
            case "s": saveAction(); return
            case "p": pinWindow(); return
            case "z":
                if flags.contains(.shift) { redoAction() }
                else { undoAction() }
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

// MARK: - Pro UI Controls

private final class ToolbarIconButton: NSButton {
    var isToolActive: Bool = false {
        didSet { updateAppearance() }
    }
    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }
    private var isHovered: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    init(symbolName: String, tooltip: String, size: CGFloat = 28, symbolSize: CGFloat = 13.5) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        let cfg = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .medium)
        self.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: tooltip)?.withSymbolConfiguration(cfg)
        self.toolTip = tooltip
        self.isBordered = false
        self.setButtonType(.momentaryPushIn)
        self.imagePosition = .imageOnly
        self.imageScaling = .scaleNone
        self.wantsLayer = true
        self.layer?.cornerRadius = 7
        self.translatesAutoresizingMaskIntoConstraints = false
        self.widthAnchor.constraint(equalToConstant: size).isActive = true
        self.heightAnchor.constraint(equalToConstant: size).isActive = true
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    private func updateAppearance() {
        guard let layer else { return }
        alphaValue = isEnabled ? 1.0 : 0.34
        if isToolActive {
            layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.95).cgColor
            layer.borderWidth = 1
            layer.borderColor = NSColor.white.withAlphaComponent(0.30).cgColor
            contentTintColor = .white
        } else if isHovered && isEnabled {
            layer.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
            layer.borderWidth = 0
            contentTintColor = .white
        } else {
            layer.backgroundColor = NSColor.clear.cgColor
            layer.borderWidth = 0
            contentTintColor = NSColor.labelColor.withAlphaComponent(0.84)
        }
    }
}

private final class CenteredPillButtonCell: NSButtonCell {
    var pillTintColor: NSColor = .labelColor

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let attr = attributedTitle
        let textSize = title.isEmpty ? .zero : attr.size()
        let img = image
        let imgSize = img?.size ?? .zero
        let hasImg = img != nil
        let hasText = !title.isEmpty
        let gap: CGFloat = (hasImg && hasText) ? 5.0 : 0.0

        let contentW = imgSize.width + gap + textSize.width
        var x = floor((cellFrame.width - contentW) / 2.0)

        if let img, imgSize.width > 0, imgSize.height > 0 {
            let imgY = floor((cellFrame.height - imgSize.height) / 2.0)
            let imgRect = NSRect(x: x, y: imgY, width: imgSize.width, height: imgSize.height)
            let tinted = NSImage(size: imgSize, flipped: false) { drawRect in
                img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                self.pillTintColor.set()
                drawRect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: imgRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            x += imgSize.width + gap
        }

        if hasText {
            let textY = floor((cellFrame.height - textSize.height) / 2.0)
            attr.draw(at: NSPoint(x: x, y: textY))
        }
    }
}

private final class ToolbarPillButton: NSButton {
    override class var cellClass: AnyClass? {
        get { CenteredPillButtonCell.self }
        set {}
    }

    var isToolHighlighted: Bool = false {
        didSet { updateAppearance() }
    }
    private let isAccent: Bool
    private let pillHeight: CGFloat
    private var isHovered: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    init(title: String, symbolName: String?, isAccent: Bool, height: CGFloat = 26) {
        self.isAccent = isAccent
        self.pillHeight = height
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: height))
        self.title = title
        if let symbolName {
            let cfg = NSImage.SymbolConfiguration(pointSize: height <= 23 ? 10.5 : 11.5, weight: .semibold)
            self.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?.withSymbolConfiguration(cfg)
            self.imagePosition = .imageLeading
        } else {
            self.imagePosition = .noImage
        }
        self.font = .systemFont(ofSize: height <= 23 ? 11 : 11.5, weight: .semibold)
        self.isBordered = false
        self.setButtonType(.momentaryPushIn)
        self.wantsLayer = true
        self.layer?.cornerRadius = height / 2
        self.translatesAutoresizingMaskIntoConstraints = false
        self.heightAnchor.constraint(equalToConstant: height).isActive = true
        self.contentTintColor = isAccent ? .white : .labelColor
        updateAppearance()
    }

    override var intrinsicContentSize: NSSize {
        let attr = attributedTitle
        let textW = title.isEmpty ? 0 : ceil(attr.size().width)
        let imgW = image.map { ceil($0.size.width) } ?? 0
        let gap: CGFloat = (image != nil && !title.isEmpty) ? 5.0 : 0.0
        let hPad: CGFloat = pillHeight <= 21 ? 9.0 : (pillHeight <= 24 ? 10.5 : 12.0)
        return NSSize(width: max(pillHeight, imgW + gap + textW + hPad * 2), height: pillHeight)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    private func updateAppearance() {
        guard let layer else { return }
        let pillFont = font ?? .systemFont(ofSize: pillHeight <= 23 ? 11 : 11.5, weight: .semibold)
        if isAccent || isToolHighlighted {
            layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isHovered ? 1.0 : 0.88).cgColor
            layer.borderWidth = 1
            layer.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
            contentTintColor = .white
            (cell as? CenteredPillButtonCell)?.pillTintColor = .white
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: pillFont, .foregroundColor: NSColor.white]
            )
        } else {
            layer.backgroundColor = NSColor.white.withAlphaComponent(isHovered ? 0.16 : 0.09).cgColor
            layer.borderWidth = 1
            layer.borderColor = NSColor.white.withAlphaComponent(0.11).cgColor
            contentTintColor = .labelColor
            (cell as? CenteredPillButtonCell)?.pillTintColor = .labelColor
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: pillFont, .foregroundColor: NSColor.labelColor]
            )
        }
        needsDisplay = true
    }
}

private final class ColorSwatchButton: NSButton {
    var isSelectedSwatch: Bool = false {
        didSet { updateAppearance() }
    }
    private let swatchColor: NSColor

    init(color: NSColor, tooltip: String) {
        self.swatchColor = color
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        self.title = ""
        self.toolTip = tooltip
        self.isBordered = false
        self.setButtonType(.momentaryPushIn)
        self.wantsLayer = true
        self.layer?.cornerRadius = 9
        self.translatesAutoresizingMaskIntoConstraints = false
        self.widthAnchor.constraint(equalToConstant: 18).isActive = true
        self.heightAnchor.constraint(equalToConstant: 18).isActive = true
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateAppearance() {
        guard let layer else { return }
        layer.backgroundColor = swatchColor.cgColor
        if isSelectedSwatch {
            layer.borderWidth = 2.2
            layer.borderColor = NSColor.white.cgColor
        } else {
            layer.borderWidth = 1
            layer.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        }
    }
}

private func makeStatusBarChip(title: String, tip: String, target: AnyObject?, action: Selector) -> NSButton {
    let btn = ToolbarPillButton(title: title, symbolName: nil, isAccent: false, height: 20)
    btn.toolTip = tip
    btn.target = target
    btn.action = action
    return btn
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

private func makeToolbarDivider(height: CGFloat = 18) -> NSView {
    let div = NSView()
    div.wantsLayer = true
    div.layer?.backgroundColor = NSColor.separatorColor.cgColor
    div.translatesAutoresizingMaskIntoConstraints = false
    div.widthAnchor.constraint(equalToConstant: 1).isActive = true
    div.heightAnchor.constraint(equalToConstant: height).isActive = true
    return div
}

private func makeHorizontalHairline() -> NSView {
    let line = NSView()
    line.wantsLayer = true
    line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
    line.translatesAutoresizingMaskIntoConstraints = false
    return line
}

// MARK: - Draggable Toolbar Logo (NSFilePromiseProvider)

private final class DraggableLogoView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
    private weak var canvasView: CanvasView?
    private let sourceAppName: String

    init(canvasView: CanvasView, sourceAppName: String) {
        self.canvasView = canvasView
        self.sourceAppName = sourceAppName
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 26))
        toolTip = "Drag finished screenshot to Finder / Slack / Browser"
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        let img = NSImageView(frame: bounds.insetBy(dx: 4, dy: 4))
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
        return ExportManager.generateConfiguredFilename(sourceAppName: sourceAppName, width: w, height: h, mediaType: "Screenshot", incrementCounter: true) + ".png"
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
    let onChange: (BackdropConfig, String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Enable Backdrop", isOn: $config.enabled)
                .font(.headline)
                .onChange(of: config.enabled) { _, _ in onChange(config, "Toggle Backdrop") }

            HStack(spacing: 8) {
                ForEach(BackdropRenderer.presets, id: \.name) { preset in
                    Button {
                        config.enabled = true
                        config.gradientStart = CodableColor(hex: preset.start)
                        config.gradientMid = CodableColor(hex: preset.mid)
                        config.gradientEnd = CodableColor(hex: preset.end)
                        onChange(config, "Backdrop Preset")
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
                    .onChange(of: config.padding) { _, _ in onChange(config, nil) }
            }
            HStack {
                Text("Corners").frame(width: 72, alignment: .leading)
                Slider(value: $config.cornerRadius, in: 0...64, step: 2)
                    .onChange(of: config.cornerRadius) { _, _ in onChange(config, nil) }
                Text(config.cornerRadius <= 0 ? "Off" : "\(Int(config.cornerRadius))px")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            HStack {
                Text("Shadow").frame(width: 72, alignment: .leading)
                Slider(value: $config.shadowRadius, in: 0...60, step: 2)
                    .onChange(of: config.shadowRadius) { _, _ in onChange(config, nil) }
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
                    ToastHUD.shared.show(message: "Default Borders Saved", symbol: "checkmark.circle")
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
            .onChange(of: config.aspectRatio) { _, _ in onChange(config, "Backdrop Aspect") }

            Toggle("macOS Window Chrome ● ● ●", isOn: $config.showWindowChrome)
                .onChange(of: config.showWindowChrome) { _, _ in onChange(config, "Toggle Window Chrome") }

            if config.showWindowChrome {
                HStack {
                    Text("Bar Size").frame(width: 72, alignment: .leading)
                    Slider(value: $config.windowChromeHeight, in: 36...120, step: 2)
                        .onChange(of: config.windowChromeHeight) { _, _ in onChange(config, nil) }
                    Text("\(Int(config.windowChromeHeight))px")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                HStack {
                    Toggle("Dark Bar", isOn: $config.windowChromeDark)
                        .onChange(of: config.windowChromeDark) { _, _ in onChange(config, "Window Chrome Theme") }
                    TextField("Window Title", text: $config.windowChromeTitle)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: config.windowChromeTitle) { _, _ in onChange(config, nil) }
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
    @State private var spotlightDim: Int
    @State private var isRoughStyle: Bool
    @State private var hasPointerTail: Bool = false

    init(canvasView: CanvasView) {
        self.canvasView = canvasView
        _fillOpacity = State(initialValue: Double(canvasView.fillOpacity))
        _fontSize = State(initialValue: Double(canvasView.fontSize))
        _arrowStyle = State(initialValue: canvasView.arrowStyle)
        _spotlightDim = State(initialValue: canvasView.spotlightDimLevel)
        _isRoughStyle = State(initialValue: canvasView.isRoughStyle)
        _hasPointerTail = State(initialValue: canvasView.selectedAnnotation?.hasPointerTail ?? false)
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
                            if $0.kind == .text || $0.kind == .callout {
                                var pill = $0.fillColor.a > 0.05 ? $0.fillColor : CanvasView.contrastPillColor(for: $0.strokeColor.nsColor)
                                pill.a = CGFloat(val)
                                $0.fillColor = pill
                            } else {
                                $0.fillColor = CodableColor(nsColor: $0.strokeColor.nsColor.withAlphaComponent(CGFloat(val)))
                            }
                        }
                    }
            }

            HStack {
                Text("Font Size").frame(width: 85, alignment: .leading)
                Slider(value: $fontSize, in: 14...96, step: 1)
                    .onChange(of: fontSize) { _, val in
                        let sz = CGFloat(val)
                        canvasView.fontSize = sz
                        canvasView.updateSelectedAnnotation {
                            $0.fontSize = sz
                            if $0.kind == .text || $0.kind == .callout || $0.kind == .keycap {
                                $0.rect.size = CanvasView.fittedTextRectSize(text: $0.text, fontSize: sz, kind: $0.kind)
                            }
                        }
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

            Stepper("Spotlight Dim: \(spotlightDim * 10)%", value: $spotlightDim, in: 1...9)
                .onChange(of: spotlightDim) { _, val in
                    canvasView.spotlightDimLevel = val
                    canvasView.updateSelectedAnnotation { $0.spotlightDimLevel = val }
                }

            Toggle("Hand-Drawn Rough Style", isOn: $isRoughStyle)
                .onChange(of: isRoughStyle) { _, on in
                    canvasView.isRoughStyle = on
                    canvasView.updateSelectedAnnotation { $0.isRough = on }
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
