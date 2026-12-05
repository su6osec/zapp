import Cocoa
@preconcurrency import AVFoundation

enum WebcamShape: String, CaseIterable, Codable, Identifiable {
    case circle
    case squircle
    case capsule
    case landscapeCard
    case hexagon
    case diamond
    case arch
    case blob

    var id: String { rawValue }

    var title: String {
        switch self {
        case .circle: return "Circle"
        case .squircle: return "Squircle"
        case .capsule: return "Vertical Pill"
        case .landscapeCard: return "16:9 Studio"
        case .hexagon: return "Hexagon"
        case .diamond: return "Diamond"
        case .arch: return "Arch"
        case .blob: return "Organic Blob"
        }
    }

    var symbolName: String {
        switch self {
        case .circle: return "circle.fill"
        case .squircle: return "app.fill"
        case .capsule: return "capsule.portrait.fill"
        case .landscapeCard: return "rectangle.fill"
        case .hexagon: return "hexagon.fill"
        case .diamond: return "diamond.fill"
        case .arch: return "rectangle.topthird.inset.filled"
        case .blob: return "seal.fill"
        }
    }

    func aspectRatioSize(baseExtent: CGFloat) -> NSSize {
        switch self {
        case .capsule, .arch:
            return NSSize(width: round(baseExtent * 0.78), height: round(baseExtent * 1.08))
        case .landscapeCard:
            return NSSize(width: round(baseExtent * 1.32), height: round(baseExtent * 0.84))
        default:
            return NSSize(width: round(baseExtent), height: round(baseExtent))
        }
    }

    func maskPath(in bounds: CGRect) -> CGPath {
        let inset = bounds.insetBy(dx: 4, dy: 4)
        switch self {
        case .circle:
            let side = min(inset.width, inset.height)
            let square = CGRect(x: inset.midX - side / 2, y: inset.midY - side / 2, width: side, height: side)
            return CGPath(ellipseIn: square, transform: nil)

        case .squircle:
            let side = min(inset.width, inset.height)
            let square = CGRect(x: inset.midX - side / 2, y: inset.midY - side / 2, width: side, height: side)
            return NSBezierPath(roundedRect: square, xRadius: side * 0.27, yRadius: side * 0.27).cgPath

        case .capsule:
            let radius = min(inset.width, inset.height) / 2
            return CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)

        case .landscapeCard:
            return CGPath(roundedRect: inset, cornerWidth: 18, cornerHeight: 18, transform: nil)

        case .hexagon:
            let cx = inset.midX
            let cy = inset.midY
            let r = min(inset.width, inset.height) / 2
            let pts = (0..<6).map { i -> CGPoint in
                let angle = CGFloat(i) * (.pi / 3.0) - (.pi / 2.0)
                return CGPoint(x: cx + r * cos(angle), y: cy + r * sin(angle))
            }
            return roundedPolygonPath(points: pts, cornerRadius: r * 0.16)

        case .diamond:
            let cx = inset.midX
            let cy = inset.midY
            let rx = inset.width / 2
            let ry = inset.height / 2
            let pts = [
                CGPoint(x: cx, y: cy + ry),
                CGPoint(x: cx + rx, y: cy),
                CGPoint(x: cx, y: cy - ry),
                CGPoint(x: cx - rx, y: cy)
            ]
            return roundedPolygonPath(points: pts, cornerRadius: min(rx, ry) * 0.24)

        case .arch:
            let p = CGMutablePath()
            let rTop = inset.width / 2
            let rBot = min(18, inset.width * 0.16)
            let centerTopY = inset.maxY - rTop
            p.move(to: CGPoint(x: inset.minX + rBot, y: inset.minY))
            p.addLine(to: CGPoint(x: inset.maxX - rBot, y: inset.minY))
            p.addQuadCurve(to: CGPoint(x: inset.maxX, y: inset.minY + rBot), control: CGPoint(x: inset.maxX, y: inset.minY))
            p.addLine(to: CGPoint(x: inset.maxX, y: centerTopY))
            p.addArc(center: CGPoint(x: inset.midX, y: centerTopY), radius: rTop, startAngle: 0, endAngle: .pi, clockwise: false)
            p.addLine(to: CGPoint(x: inset.minX, y: inset.minY + rBot))
            p.addQuadCurve(to: CGPoint(x: inset.minX + rBot, y: inset.minY), control: CGPoint(x: inset.minX, y: inset.minY))
            p.closeSubpath()
            return p

        case .blob:
            // Smooth 8-lobe organic rounded blob
            let cx = inset.midX
            let cy = inset.midY
            let baseR = min(inset.width, inset.height) * 0.44
            let steps = 64
            let p = CGMutablePath()
            for i in 0..<steps {
                let theta = CGFloat(i) / CGFloat(steps) * .pi * 2.0
                let wobble = 1.0 + 0.085 * sin(3.0 * theta + 0.4) + 0.045 * cos(5.0 * theta - 0.8)
                let r = baseR * wobble
                let pt = CGPoint(x: cx + r * cos(theta), y: cy + r * sin(theta))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            p.closeSubpath()
            return p
        }
    }

    private func roundedPolygonPath(points: [CGPoint], cornerRadius: CGFloat) -> CGPath {
        guard points.count >= 3 else { return CGMutablePath() }
        let path = CGMutablePath()
        let count = points.count
        for i in 0..<count {
            let prev = points[(i - 1 + count) % count]
            let curr = points[i]
            let next = points[(i + 1) % count]

            let v1 = CGPoint(x: prev.x - curr.x, y: prev.y - curr.y)
            let v2 = CGPoint(x: next.x - curr.x, y: next.y - curr.y)
            let l1 = max(1, hypot(v1.x, v1.y))
            let l2 = max(1, hypot(v2.x, v2.y))
            let d = min(cornerRadius, min(l1, l2) * 0.4)

            let p1 = CGPoint(x: curr.x + v1.x / l1 * d, y: curr.y + v1.y / l1 * d)
            let p2 = CGPoint(x: curr.x + v2.x / l2 * d, y: curr.y + v2.y / l2 * d)
            if i == 0 {
                path.move(to: p1)
            } else {
                path.addLine(to: p1)
            }
            path.addQuadCurve(to: p2, control: curr)
        }
        path.closeSubpath()
        return path
    }
}

enum WebcamBorderStyle: String, CaseIterable, Codable, Identifiable {
    case none
    case frosted
    case neonGradient
    case sunsetGlow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Borderless"
        case .frosted: return "Frosted White"
        case .neonGradient: return "Neon Ring"
        case .sunsetGlow: return "Zapp Glow"
        }
    }
}

enum WebcamBubbleSize: String, CaseIterable, Codable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var points: CGFloat {
        switch self {
        case .small: return 148
        case .medium: return 196
        case .large: return 256
        }
    }
}

@MainActor
final class WebcamBubbleController {
    static let shared = WebcamBubbleController()

    private var panel: WebcamBubblePanel?
    private var captureSession: AVCaptureSession?
    private var activeDeviceID: String?
    private var cameraGeneration: Int = 0
    private let cameraQueue = DispatchQueue(label: "com.opensource.zapp.camera", qos: .userInitiated)
    private(set) var isVisible = false

    var windowNumber: Int? { panel?.windowNumber }

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshConfiguration),
            name: .zappSettingsChanged,
            object: nil
        )
    }

    static func availableVideoDevices() -> [AVCaptureDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return session.devices
    }

    static func topCenterOrigin(for size: CGSize, on screen: NSScreen) -> CGPoint {
        let topAnchorY: CGFloat
        if #available(macOS 12.0, *) {
            topAnchorY = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        } else {
            topAnchorY = screen.visibleFrame.maxY
        }
        let topMargin: CGFloat = 10
        let rawY = topAnchorY - size.height - topMargin
        let y = max(screen.visibleFrame.minY + 12, rawY)
        let rawX = round(screen.frame.midX - size.width / 2)
        let x = min(max(screen.visibleFrame.minX + 12, rawX), screen.visibleFrame.maxX - size.width - 12)
        return CGPoint(x: x, y: y)
    }

    func show(near regionRect: CGRect? = nil, screen: NSScreen? = nil, forceTopCenter: Bool = false) {
        guard let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let shape = AppSettings.shared.webcamShape
        let baseExtent = AppSettings.shared.webcamCustomExtent > 80
            ? AppSettings.shared.webcamCustomExtent
            : AppSettings.shared.webcamBubbleSize.points
        let size = shape.aspectRatioSize(baseExtent: baseExtent)

        let topCenter = Self.topCenterOrigin(for: size, on: targetScreen)
        let origin: CGPoint
        if forceTopCenter || panel == nil {
            origin = topCenter
        } else if let existingFrame = panel?.frame {
            origin = existingFrame.origin
        } else {
            origin = topCenter
        }

        if panel == nil {
            let p = WebcamBubblePanel(
                contentRect: NSRect(origin: origin, size: size),
                shape: shape,
                borderStyle: AppSettings.shared.webcamBorderStyle,
                mirrored: AppSettings.shared.webcamMirrorVideo,
                onChangeShape: { AppSettings.shared.webcamShape = $0 },
                onChangeBorder: { AppSettings.shared.webcamBorderStyle = $0 },
                onChangeSize: { sz in
                    AppSettings.shared.webcamCustomExtent = 0
                    AppSettings.shared.webcamBubbleSize = sz
                },
                onScrollResize: { delta in
                    let cur = AppSettings.shared.webcamCustomExtent > 80
                        ? AppSettings.shared.webcamCustomExtent
                        : AppSettings.shared.webcamBubbleSize.points
                    AppSettings.shared.webcamCustomExtent = max(110, min(360, cur + delta))
                },
                onToggleMirror: { AppSettings.shared.webcamMirrorVideo.toggle() },
                onSelectCamera: { [weak self] deviceID in
                    AppSettings.shared.webcamDeviceID = deviceID
                    self?.restartCamera()
                },
                onHide: { [weak self] in
                    self?.hide()
                }
            )
            self.panel = p
        } else if forceTopCenter {
            panel?.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        isVisible = true
        cameraGeneration += 1
        startCameraIfNeeded(into: panel!)
        refreshConfiguration()
        if forceTopCenter {
            let alignedOrigin = Self.topCenterOrigin(for: panel?.frame.size ?? size, on: targetScreen)
            panel?.setFrameOrigin(alignedOrigin)
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        cameraGeneration += 1
        isVisible = false
        panel?.detachSession()
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        stopCamera()
    }

    @objc private func refreshConfiguration() {
        guard let panel else { return }
        let shape = AppSettings.shared.webcamShape
        let baseExtent = AppSettings.shared.webcamCustomExtent > 80
            ? AppSettings.shared.webcamCustomExtent
            : AppSettings.shared.webcamBubbleSize.points
        let size = shape.aspectRatioSize(baseExtent: baseExtent)
        panel.updateAppearance(
            shape: shape,
            size: size,
            borderStyle: AppSettings.shared.webcamBorderStyle,
            mirrored: AppSettings.shared.webcamMirrorVideo
        )
    }

    private func restartCamera() {
        stopCamera()
        if let panel {
            startCameraIfNeeded(into: panel)
        }
    }

    private func startCameraIfNeeded(into panel: WebcamBubblePanel) {
        let preferredID = AppSettings.shared.webcamDeviceID
        if let session = captureSession, activeDeviceID == preferredID {
            cameraQueue.async {
                if !session.isRunning {
                    session.startRunning()
                }
            }
            panel.attachSession(session, mirrored: AppSettings.shared.webcamMirrorVideo)
            return
        }

        let gen = cameraGeneration
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.isVisible, self.cameraGeneration == gen else { return }
                guard granted else {
                    panel.showFallbackMessage("Camera Access Needed")
                    return
                }
                let devices = Self.availableVideoDevices()
                let chosen = devices.first(where: { $0.uniqueID == preferredID })
                    ?? AVCaptureDevice.default(for: .video)
                    ?? devices.first
                guard let device = chosen,
                      let input = try? AVCaptureDeviceInput(device: device) else {
                    panel.showFallbackMessage("No Camera Detected")
                    return
                }
                let session = AVCaptureSession()
                session.beginConfiguration()
                if session.canSetSessionPreset(.high) {
                    session.sessionPreset = .high
                }
                if session.canAddInput(input) {
                    session.addInput(input)
                }
                session.commitConfiguration()
                guard self.isVisible, self.cameraGeneration == gen else {
                    for inp in session.inputs { session.removeInput(inp) }
                    return
                }
                self.captureSession = session
                self.activeDeviceID = device.uniqueID
                panel.attachSession(session, mirrored: AppSettings.shared.webcamMirrorVideo)
                self.cameraQueue.async {
                    session.startRunning()
                }
            }
        }
    }

    private func stopCamera() {
        guard let session = captureSession else { return }
        captureSession = nil
        activeDeviceID = nil
        cameraQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
            session.beginConfiguration()
            for input in session.inputs {
                session.removeInput(input)
            }
            session.commitConfiguration()
        }
    }
}

private final class WebcamBubblePanel: NSPanel {
    private let containerView = WebcamShapeView()
    private let onChangeShape: (WebcamShape) -> Void
    private let onChangeBorder: (WebcamBorderStyle) -> Void
    private let onChangeSize: (WebcamBubbleSize) -> Void
    private let onScrollResize: (CGFloat) -> Void
    private let onToggleMirror: () -> Void
    private let onSelectCamera: (String) -> Void
    private let onHide: () -> Void

    init(
        contentRect: NSRect,
        shape: WebcamShape,
        borderStyle: WebcamBorderStyle,
        mirrored: Bool,
        onChangeShape: @escaping (WebcamShape) -> Void,
        onChangeBorder: @escaping (WebcamBorderStyle) -> Void,
        onChangeSize: @escaping (WebcamBubbleSize) -> Void,
        onScrollResize: @escaping (CGFloat) -> Void,
        onToggleMirror: @escaping () -> Void,
        onSelectCamera: @escaping (String) -> Void,
        onHide: @escaping () -> Void
    ) {
        self.onChangeShape = onChangeShape
        self.onChangeBorder = onChangeBorder
        self.onChangeSize = onChangeSize
        self.onScrollResize = onScrollResize
        self.onToggleMirror = onToggleMirror
        self.onSelectCamera = onSelectCamera
        self.onHide = onHide
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        containerView.frame = NSRect(origin: .zero, size: contentRect.size)
        containerView.autoresizingMask = [.width, .height]
        containerView.shape = shape
        containerView.borderStyle = borderStyle
        containerView.mirrored = mirrored
        contentView = containerView
    }

    func attachSession(_ session: AVCaptureSession, mirrored: Bool) {
        containerView.attachSession(session, mirrored: mirrored)
    }

    func detachSession() {
        containerView.detachSession()
    }

    func showFallbackMessage(_ text: String) {
        containerView.showFallbackMessage(text)
    }

    func updateAppearance(shape: WebcamShape, size: NSSize, borderStyle: WebcamBorderStyle, mirrored: Bool) {
        var r = frame
        let midX = r.midX
        let midY = r.midY
        r.size = size
        r.origin = CGPoint(x: round(midX - size.width / 2), y: round(midY - size.height / 2))
        setFrame(r, display: true)
        containerView.shape = shape
        containerView.borderStyle = borderStyle
        containerView.setMirrored(mirrored)
        containerView.layoutShapeLayers()
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 0.2 else { return }
        onScrollResize(event.scrollingDeltaY * 1.4)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let shapeHeader = NSMenuItem(title: "Face Cam Shape", action: nil, keyEquivalent: "")
        shapeHeader.isEnabled = false
        menu.addItem(shapeHeader)
        for (idx, s) in WebcamShape.allCases.enumerated() {
            let item = NSMenuItem(title: s.title, action: #selector(selectShape(_:)), keyEquivalent: "")
            item.tag = idx
            item.state = (containerView.shape == s) ? .on : .off
            item.image = NSImage(systemSymbolName: s.symbolName, accessibilityDescription: nil)
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let borderSub = NSMenu()
        for (idx, b) in WebcamBorderStyle.allCases.enumerated() {
            let item = NSMenuItem(title: b.title, action: #selector(selectBorder(_:)), keyEquivalent: "")
            item.tag = idx
            item.state = (containerView.borderStyle == b) ? .on : .off
            item.target = self
            borderSub.addItem(item)
        }
        let borderItem = NSMenuItem(title: "Frame Style", action: nil, keyEquivalent: "")
        borderItem.submenu = borderSub
        menu.addItem(borderItem)

        for (idx, sz) in WebcamBubbleSize.allCases.enumerated() {
            let item = NSMenuItem(title: "Size: \(sz.title)", action: #selector(selectSize(_:)), keyEquivalent: "")
            item.tag = idx
            item.state = (AppSettings.shared.webcamBubbleSize == sz && AppSettings.shared.webcamCustomExtent == 0) ? .on : .off
            item.target = self
            menu.addItem(item)
        }

        let mirrorItem = NSMenuItem(title: "Mirror Camera", action: #selector(toggleMirror), keyEquivalent: "")
        mirrorItem.state = containerView.mirrored ? .on : .off
        mirrorItem.target = self
        menu.addItem(mirrorItem)

        let cameras = WebcamBubbleController.availableVideoDevices()
        if cameras.count > 1 {
            let camSub = NSMenu()
            for (idx, cam) in cameras.enumerated() {
                let item = NSMenuItem(title: cam.localizedName, action: #selector(selectCamera(_:)), keyEquivalent: "")
                item.tag = idx
                item.representedObject = cam.uniqueID
                item.state = (AppSettings.shared.webcamDeviceID == cam.uniqueID) ? .on : .off
                item.target = self
                camSub.addItem(item)
            }
            let camItem = NSMenuItem(title: "Camera Input", action: nil, keyEquivalent: "")
            camItem.submenu = camSub
            menu.addItem(camItem)
        }

        menu.addItem(.separator())
        let hideItem = NSMenuItem(title: "Hide Face Cam", action: #selector(hideClicked), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)
        menu.popUp(positioning: nil, at: convertPoint(fromScreen: NSEvent.mouseLocation), in: contentView)
    }

    @objc private func selectShape(_ sender: NSMenuItem) {
        let all = WebcamShape.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        onChangeShape(all[sender.tag])
    }

    @objc private func selectBorder(_ sender: NSMenuItem) {
        let all = WebcamBorderStyle.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        onChangeBorder(all[sender.tag])
    }

    @objc private func selectSize(_ sender: NSMenuItem) {
        let all = WebcamBubbleSize.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        onChangeSize(all[sender.tag])
    }

    @objc private func toggleMirror() { onToggleMirror() }

    @objc private func selectCamera(_ sender: NSMenuItem) {
        if let uid = sender.representedObject as? String {
            onSelectCamera(uid)
        }
    }

    @objc private func hideClicked() { onHide() }
}

private final class WebcamShapeView: NSView {
    var shape: WebcamShape = .circle
    var borderStyle: WebcamBorderStyle = .frosted
    var mirrored: Bool = true

    private let videoHostLayer = CALayer()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let maskLayer = CAShapeLayer()
    private let gradientBorderLayer = CAGradientLayer()
    private let borderShapeMask = CAShapeLayer()
    private let fallbackLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        videoHostLayer.backgroundColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.16, alpha: 0.96).cgColor
        videoHostLayer.mask = maskLayer
        layer?.addSublayer(videoHostLayer)

        gradientBorderLayer.startPoint = CGPoint(x: 0, y: 0)
        gradientBorderLayer.endPoint = CGPoint(x: 1, y: 1)
        borderShapeMask.fillColor = NSColor.clear.cgColor
        borderShapeMask.strokeColor = NSColor.white.cgColor
        borderShapeMask.lineWidth = 4.0
        gradientBorderLayer.mask = borderShapeMask
        layer?.addSublayer(gradientBorderLayer)

        fallbackLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        fallbackLabel.textColor = .white
        fallbackLabel.alignment = .center
        fallbackLabel.lineBreakMode = .byWordWrapping
        fallbackLabel.translatesAutoresizingMaskIntoConstraints = false
        fallbackLabel.isHidden = true
        addSubview(fallbackLabel)
        NSLayoutConstraint.activate([
            fallbackLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            fallbackLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            fallbackLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func layout() {
        super.layout()
        layoutShapeLayers()
    }

    func setMirrored(_ mirror: Bool) {
        self.mirrored = mirror
        if let conn = previewLayer?.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = mirror
        }
    }

    func layoutShapeLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoHostLayer.frame = bounds
        previewLayer?.frame = bounds
        let p = shape.maskPath(in: bounds)
        maskLayer.frame = bounds
        maskLayer.path = p

        gradientBorderLayer.frame = bounds
        borderShapeMask.frame = bounds
        borderShapeMask.path = p

        switch borderStyle {
        case .none:
            gradientBorderLayer.isHidden = true
        case .frosted:
            gradientBorderLayer.isHidden = false
            gradientBorderLayer.colors = [
                NSColor.white.withAlphaComponent(0.88).cgColor,
                NSColor.white.withAlphaComponent(0.65).cgColor
            ]
            borderShapeMask.lineWidth = 3.5
        case .neonGradient:
            gradientBorderLayer.isHidden = false
            gradientBorderLayer.colors = [
                NSColor.systemCyan.cgColor,
                NSColor.systemIndigo.cgColor,
                NSColor.systemPink.cgColor
            ]
            borderShapeMask.lineWidth = 4.5
        case .sunsetGlow:
            gradientBorderLayer.isHidden = false
            gradientBorderLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.82, blue: 0.22, alpha: 1.0).cgColor,
                NSColor(srgbRed: 1.0, green: 0.45, blue: 0.12, alpha: 1.0).cgColor,
                NSColor(srgbRed: 1.0, green: 0.22, blue: 0.45, alpha: 1.0).cgColor
            ]
            borderShapeMask.lineWidth = 4.5
        }
        CATransaction.commit()
    }

    func attachSession(_ session: AVCaptureSession, mirrored: Bool) {
        fallbackLabel.isHidden = true
        if previewLayer == nil {
            let pLayer = AVCaptureVideoPreviewLayer(session: session)
            pLayer.videoGravity = .resizeAspectFill
            pLayer.frame = bounds
            videoHostLayer.addSublayer(pLayer)
            previewLayer = pLayer
        } else {
            previewLayer?.session = session
        }
        setMirrored(mirrored)
        layoutShapeLayers()
    }

    func detachSession() {
        previewLayer?.session = nil
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
    }

    func showFallbackMessage(_ text: String) {
        fallbackLabel.stringValue = text
        fallbackLabel.isHidden = false
    }
}
