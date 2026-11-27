import Cocoa

final class PinnedWindowController: NSWindowController {
    private static var activePins: [PinnedWindowController] = []

    static var activeCount: Int { activePins.count }

    static func closeAllPins() {
        let pins = activePins
        for pin in pins {
            pin.closePin()
        }
    }

    private let cgImage: CGImage
    private let aspectRatio: CGFloat

    init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.aspectRatio = CGFloat(cgImage.width) / max(1.0, CGFloat(cgImage.height))

        let screen = NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let maxInitW = min(560.0, vf.width * 0.5)
        let scale = screen?.backingScaleFactor ?? 2.0
        let ptW = min(maxInitW, CGFloat(cgImage.width) / scale)
        let ptH = ptW / aspectRatio
        let rect = NSRect(
            x: vf.midX - ptW / 2,
            y: vf.midY - ptH / 2,
            width: max(120, ptW),
            height: max(80, ptH)
        )

        let panel = PinnedPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        super.init(window: panel)

        let view = PinnedImageView(cgImage: cgImage)
        view.onScrollResize = { [weak self] deltaY in
            self?.resizeByScroll(deltaY: deltaY)
        }
        view.onDoubleClick = { [weak self] in
            guard let self else { return }
            CaptureEngine.shared.openImageInEditor(self.cgImage, sourceAppName: "Pinned")
        }
        view.onSetOpacity = { [weak self] alpha in
            guard let self, let win = self.window else { return }
            win.alphaValue = alpha
            // Shadowless when semi-transparent so it doesn't ghost behind the image
            win.hasShadow = (alpha >= 0.99)
        }
        view.onCopy = { [weak self] in
            guard let self else { return }
            ExportManager.copyToClipboard(cgImage: self.cgImage)
            ToastHUD.shared.show(message: "Copied Pinned Image")
        }
        view.onClose = { [weak self] in
            self?.closePin()
        }
        panel.onEscOrClose = { [weak self] in
            self?.closePin()
        }
        panel.contentView = view
        Self.activePins.append(self)
        NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        window?.makeKeyAndOrderFront(nil)
    }

    private func resizeByScroll(deltaY: CGFloat) {
        guard let win = window else { return }
        let factor = 1.0 + deltaY * 0.012
        let newW = max(120, min(1800, win.frame.width * factor))
        let newH = newW / aspectRatio
        let center = CGPoint(x: win.frame.midX, y: win.frame.midY)
        let newFrame = NSRect(x: center.x - newW / 2, y: center.y - newH / 2, width: newW, height: newH)
        win.setFrame(newFrame, display: true)
    }

    func closePin() {
        window?.orderOut(nil)
        window?.close()
        Self.activePins.removeAll { $0 === self }
        NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
    }
}

private final class PinnedPanel: NSPanel {
    var onEscOrClose: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscOrClose?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onEscOrClose?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            onEscOrClose?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class NonDraggableGlassPill: NSVisualEffectView {
    override var mouseDownCanMoveWindow: Bool { false }
}

private final class PinToolbarButton: NSButton {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PinnedImageView: NSView {
    let cgImage: CGImage
    var onScrollResize: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onCopy: (() -> Void)?
    var onClose: (() -> Void)?

    private let controlPill = NonDraggableGlassPill()
    private let copyBtn = PinToolbarButton()
    private let editBtn = PinToolbarButton()
    private let opacityBtn = PinToolbarButton()
    private let unpinBtn = PinToolbarButton()
    private var trackingArea: NSTrackingArea?
    private let opacitySteps: [CGFloat] = [1.0, 0.75, 0.45]
    private var opacityIndex = 0

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(cgImage: CGImage) {
        self.cgImage = cgImage
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor

        setupFloatingToolbar()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupFloatingToolbar() {
        controlPill.material = .hudWindow
        controlPill.blendingMode = .withinWindow
        controlPill.state = .active
        controlPill.wantsLayer = true
        controlPill.layer?.cornerRadius = 12
        controlPill.layer?.borderWidth = 1
        controlPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        controlPill.alphaValue = 0.85
        controlPill.translatesAutoresizingMaskIntoConstraints = false

        configurePillButton(copyBtn, symbol: "doc.on.clipboard", tip: "Copy Image", tint: .labelColor, action: #selector(actCopy))
        configurePillButton(editBtn, symbol: "pencil", tip: "Open in Editor", tint: .labelColor, action: #selector(actOpen))
        configurePillButton(opacityBtn, symbol: "circle.lefthalf.filled", tip: "Cycle Opacity (100% / 75% / 45%)", tint: .labelColor, action: #selector(actCycleOpacity))
        configurePillButton(unpinBtn, symbol: "xmark", tip: "Unpin & Close (⎋)", tint: .systemRed, action: #selector(actClose))

        copyBtn.isHidden = true
        editBtn.isHidden = true
        opacityBtn.isHidden = true

        let stack = NSStackView(views: [copyBtn, editBtn, opacityBtn, unpinBtn])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false

        controlPill.addSubview(stack)
        addSubview(controlPill)

        NSLayoutConstraint.activate([
            controlPill.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            controlPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            stack.topAnchor.constraint(equalTo: controlPill.topAnchor),
            stack.bottomAnchor.constraint(equalTo: controlPill.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: controlPill.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: controlPill.trailingAnchor)
        ])
    }

    private func configurePillButton(_ btn: PinToolbarButton, symbol: String, tip: String, tint: NSColor, action: Selector) {
        btn.title = ""
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        btn.isBordered = false
        btn.contentTintColor = tint
        btn.toolTip = tip
        btn.target = self
        btn.action = action
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.widthAnchor.constraint(equalToConstant: 20).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 20).isActive = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            controlPill.animator().alphaValue = 1.0
            copyBtn.isHidden = false
            editBtn.isHidden = false
            opacityBtn.isHidden = false
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            controlPill.animator().alphaValue = 0.85
            copyBtn.isHidden = true
            editBtn.isHidden = true
            opacityBtn.isHidden = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.draw(cgImage, in: bounds)
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollResize?(event.scrollingDeltaY)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        window?.makeKey()
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Unpin & Close", action: #selector(actClose), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open in Editor", action: #selector(actOpen), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Image", action: #selector(actCopy), keyEquivalent: "").target = self
        menu.addItem(.separator())

        let opItem = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for pct in [100, 75, 50, 25] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(actOpacity(_:)), keyEquivalent: "")
            item.tag = pct
            item.target = self
            sub.addItem(item)
        }
        opItem.submenu = sub
        menu.addItem(opItem)
        return menu
    }

    @objc private func actOpen() { onDoubleClick?() }
    @objc private func actCopy() { onCopy?() }
    @objc private func actCycleOpacity() {
        opacityIndex = (opacityIndex + 1) % opacitySteps.count
        onSetOpacity?(opacitySteps[opacityIndex])
    }
    @objc private func actOpacity(_ sender: NSMenuItem) { onSetOpacity?(CGFloat(sender.tag) / 100.0) }
    @objc private func actClose() { onClose?() }
}
