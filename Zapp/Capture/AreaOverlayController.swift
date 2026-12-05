import Cocoa
import ScreenCaptureKit
import ApplicationServices

enum OverlaySelectionMode {
    case area
    case window
    case recordWindow
    case scrolling
    case ocr
    case record
    case addCapture
    case eyedropper

    var isWindowSelection: Bool {
        self == .window || self == .recordWindow
    }
}

enum SelectionQuickAction {
    case edit
    case copy
    case save
    case pin
    case ocr
    case scroll
    case record
}

final class AreaOverlayController: NSWindowController {
    private var overlayView: AreaOverlayView!
    private var completion: ((OverlayResult?) -> Void)?

    enum OverlayResult {
        case rect(CGRect, NSScreen, CGImage)
        case rectAction(CGRect, NSScreen, CGImage, SelectionQuickAction)
        case window(SCWindow, NSScreen, CGRect?)
        case eyedropperColor(PixelColorInfo, String)
    }

    init(
        screen: NSScreen,
        frozenImage: CGImage,
        windows: [SCWindow],
        mode: OverlaySelectionMode,
        completion: @escaping (OverlayResult?) -> Void
    ) {
        self.completion = completion
        let window = AreaOverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.level = .screenSaver
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        super.init(window: window)

        overlayView = AreaOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screen: screen,
            frozenImage: frozenImage,
            windows: windows,
            mode: mode
        )
        overlayView.onComplete = { [weak self] result in
            self?.finish(with: result)
        }
        window.contentView = overlayView
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        guard let window else { return }
        // Do NOT call NSApp.activate(ignoringOtherApps:) for overlay selection — activating Zapp
        // deactivates the frontmost app and turns its red/yellow/green window buttons gray!
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(overlayView)
        NSCursor.crosshair.push()
    }

    private func finish(with result: OverlayResult?) {
        NSCursor.pop()
        window?.orderOut(nil)
        let cb = completion
        completion = nil
        cb?(result)
    }
}

private final class AreaOverlayWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class AreaOverlayView: NSView {
    let screen: NSScreen
    let frozenImage: CGImage
    let windows: [SCWindow]
    let mode: OverlaySelectionMode
    var onComplete: ((AreaOverlayController.OverlayResult?) -> Void)?

    private var cursorPt: CGPoint = .zero
    private var virtualCursor: CGPoint = .zero
    private var lastRawMouse: CGPoint?
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var isDragging = false

    private var loupeEnabled = false
    private var zoom10xActive = false
    private var slowModeActive = false
    private var squareLockActive = false
    private var spaceMoveActive = false
    private var hoveredWindow: SCWindow?
    private var hoveredWindowEffectiveFrame: CGRect?
    private lazy var dockBarGlobalFrame: CGRect? = Self.computeDockGlobalRect(on: screen)
    private var bitmapBuffer: BitmapBuffer?
    private var eyedropperFormatIndex: Int = 0
    private var showingActionBar: Bool = false
    private var actionBarContainer: NSVisualEffectView?

    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        frame: NSRect,
        screen: NSScreen,
        frozenImage: CGImage,
        windows: [SCWindow],
        mode: OverlaySelectionMode
    ) {
        self.screen = screen
        self.frozenImage = frozenImage
        self.windows = windows
        self.mode = mode
        super.init(frame: frame)

        if mode == .eyedropper {
            self.loupeEnabled = true
            self.bitmapBuffer = BitmapBuffer(cgImage: frozenImage)
        }

        let globalMouse = NSEvent.mouseLocation
        let local = convertFromGlobal(globalMouse)
        cursorPt = local
        virtualCursor = local
        updateHoveredWindow()
    }

    required init?(coder: NSCoder) { fatalError() }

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

    private func convertFromGlobal(_ globalPt: NSPoint) -> CGPoint {
        CGPoint(
            x: globalPt.x - screen.frame.minX,
            y: screen.frame.maxY - globalPt.y
        )
    }

    private func updateCursor(from event: NSEvent) {
        let raw = convert(event.locationInWindow, from: nil)
        if slowModeActive, let last = lastRawMouse {
            virtualCursor.x += (raw.x - last.x) * 0.25
            virtualCursor.y += (raw.y - last.y) * 0.25
        } else {
            virtualCursor = raw
        }
        lastRawMouse = raw
        virtualCursor.x = max(0, min(bounds.width, virtualCursor.x))
        virtualCursor.y = max(0, min(bounds.height, virtualCursor.y))
        cursorPt = virtualCursor
    }

    private struct SelectableWindowTarget {
        let window: SCWindow
        let frame: CGRect
        let displayTitle: String
        let cropOverride: CGRect?
    }

    private static func computeDockGlobalRect(on screen: NSScreen) -> CGRect? {
        if let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
            let ax = AXUIElementCreateApplication(dockApp.processIdentifier)
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    var roleRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef)
                    if (roleRef as? String) == "AXList" {
                        var posRef: CFTypeRef?
                        var sizeRef: CFTypeRef?
                        AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &posRef)
                        AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeRef)
                        var pos = CGPoint.zero
                        var sz = CGSize.zero
                        if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pos) }
                        if let s = sizeRef { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
                        if sz.width >= 40 && sz.height >= 24 {
                            return CGRect(origin: pos, size: sz).insetBy(dx: -8, dy: -6)
                        }
                    }
                }
            }
        }
        // Fallback band derived from visibleFrame vs full screen frame
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let bottomH = max(0, screen.visibleFrame.minY - screen.frame.minY)
        if bottomH >= 24 {
            let yTop = (primaryMaxY - screen.frame.maxY) + (screen.frame.height - bottomH)
            return CGRect(x: screen.frame.minX + 16, y: yTop, width: screen.frame.width - 32, height: bottomH)
        }
        let leftW = max(0, screen.visibleFrame.minX - screen.frame.minX)
        if leftW >= 24 {
            return CGRect(x: screen.frame.minX, y: primaryMaxY - screen.frame.maxY + 32, width: leftW, height: screen.frame.height - 64)
        }
        let rightW = max(0, screen.frame.maxX - screen.visibleFrame.maxX)
        if rightW >= 24 {
            return CGRect(x: screen.visibleFrame.maxX, y: primaryMaxY - screen.frame.maxY + 32, width: rightW, height: screen.frame.height - 64)
        }
        return nil
    }

    private func selectableTargets() -> [SelectableWindowTarget] {
        let selfWinID = CGWindowID(window?.windowNumber ?? 0)
        var results: [(layer: Int, index: Int, target: SelectableWindowTarget)] = []

        for (idx, win) in windows.enumerated() {
            guard win.isOnScreen else { continue }
            if win.windowID == selfWinID { continue }

            let bundle = win.owningApplication?.bundleIdentifier ?? ""
            let title = win.title ?? ""
            let layer = win.windowLayer
            let f = win.frame

            // Skip fullscreen desktop wallpaper / backstop / raw Finder wallpaper canvas
            if title == "Wallpaper" || title.contains("Backstop") || title == "underbelly" || bundle == "com.apple.WindowManager" {
                continue
            }
            if bundle == "com.apple.finder" && f.size == screen.frame.size && layer < 0 {
                continue
            }

            // Dock (compute actual visible Dock strip instead of full-screen transparent Dock canvas)
            if bundle == "com.apple.dock" && layer == 20 {
                if let dockRect = dockBarGlobalFrame {
                    results.append((layer, idx, SelectableWindowTarget(window: win, frame: dockRect, displayTitle: "Dock", cropOverride: dockRect)))
                }
                continue
            }

            // Skip tiny invisible helpers
            guard f.width >= 20 && f.height >= 16 else { continue }

            // Desktop Widgets (Notification Center WidgetKit surfaces)
            if bundle == "com.apple.notificationcenterui" || layer == -2147483601 {
                if f.width >= screen.frame.width && f.height >= screen.frame.height { continue }
                let label = title.isEmpty ? "Widget" : "Widget — \(title.components(separatedBy: ":").last ?? title)"
                results.append((layer, idx, SelectableWindowTarget(window: win, frame: f, displayTitle: label, cropOverride: nil)))
                continue
            }

            // Menu Bar & Menu Bar Extras
            if layer == 24 || layer == 25 || title == "Menubar" {
                let label = title == "Menubar" || title.isEmpty ? (win.owningApplication?.applicationName ?? "Menu Bar") : title
                results.append((layer, idx, SelectableWindowTarget(window: win, frame: f, displayTitle: label, cropOverride: nil)))
                continue
            }

            // Standard App Windows, Floating Panels, Popovers, Control Center & Alerts
            if layer >= 0 && layer < 1000 {
                let appName = win.owningApplication?.applicationName ?? (title.isEmpty ? "Window" : title)
                results.append((layer, idx, SelectableWindowTarget(window: win, frame: f, displayTitle: appName, cropOverride: nil)))
            }
        }

        // Front-most highest windowLayer first; preserve SCWindow order within same layer
        results.sort {
            if $0.layer != $1.layer { return $0.layer > $1.layer }
            return $0.index < $1.index
        }
        return results.map(\.target)
    }

    private func updateHoveredWindow() {
        guard mode.isWindowSelection else { return }
        // SCWindow.frame uses top-left global screen coordinates (primary display origin at top-left)
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let globalTopLeft = CGPoint(
            x: screen.frame.minX + cursorPt.x,
            y: (primaryMaxY - screen.frame.maxY) + cursorPt.y
        )
        if let hit = selectableTargets().first(where: { $0.frame.contains(globalTopLeft) }) {
            hoveredWindow = hit.window
            hoveredWindowEffectiveFrame = hit.frame
        } else {
            hoveredWindow = nil
            hoveredWindowEffectiveFrame = nil
        }
    }

    private func currentSelectionRect() -> CGRect? {
        guard let start = dragStart, let cur = dragCurrent else { return nil }
        var dx = cur.x - start.x
        var dy = cur.y - start.y
        if squareLockActive {
            let side = max(abs(dx), abs(dy))
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        let end = CGPoint(x: start.x + dx, y: start.y + dy)
        return CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    // MARK: - Mouse Events

    override func mouseMoved(with event: NSEvent) {
        updateCursor(from: event)
        updateHoveredWindow()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        updateCursor(from: event)
        if mode == .eyedropper {
            if let sampled = currentEyedropperSample() {
                onComplete?(.eyedropperColor(sampled.info, sampled.formatted))
            } else {
                onComplete?(nil)
            }
            return
        }
        if mode.isWindowSelection {
            if let win = hoveredWindow {
                let crop = (win.owningApplication?.bundleIdentifier == "com.apple.dock" && win.windowLayer == 20) ? hoveredWindowEffectiveFrame : nil
                onComplete?(.window(win, screen, crop))
            } else {
                onComplete?(nil)
            }
            return
        }
        hideActionBar()
        dragStart = cursorPt
        dragCurrent = cursorPt
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let prev = cursorPt
        updateCursor(from: event)
        if isDragging {
            if spaceMoveActive, let s = dragStart {
                let ddx = cursorPt.x - prev.x
                let ddy = cursorPt.y - prev.y
                dragStart = CGPoint(x: s.x + ddx, y: s.y + ddy)
            }
            dragCurrent = cursorPt
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        updateCursor(from: event)
        dragCurrent = cursorPt
        if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
            if mode == .area && AppSettings.shared.showSelectionActionBar {
                showActionBar(for: rect)
                needsDisplay = true
            } else {
                onComplete?(.rect(rect, screen, frozenImage))
            }
        } else {
            dragStart = nil
            dragCurrent = nil
            needsDisplay = true
        }
    }

    // MARK: - Keyboard Events

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if mode == .area,
           event.modifierFlags.contains(.command),
           let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .copy))
                return true
            case "s":
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .save))
                return true
            case "p":
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .pin))
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        let flags = event.modifierFlags
        slowModeActive = flags.contains(.command)
        squareLockActive = flags.contains(.shift)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let keyCode = Int(event.keyCode)
        if mode == .eyedropper {
            switch keyCode {
            case 53: // Esc
                onComplete?(nil)
                return
            case 49, 48: // Space or Tab -> cycle color format
                eyedropperFormatIndex = (eyedropperFormatIndex + 1) % 5
                needsDisplay = true
                return
            case 18: eyedropperFormatIndex = 0; needsDisplay = true; return
            case 19: eyedropperFormatIndex = 1; needsDisplay = true; return
            case 20: eyedropperFormatIndex = 2; needsDisplay = true; return
            case 21: eyedropperFormatIndex = 3; needsDisplay = true; return
            case 23: eyedropperFormatIndex = 4; needsDisplay = true; return
            case 36, 76:
                if let sampled = currentEyedropperSample() {
                    onComplete?(.eyedropperColor(sampled.info, sampled.formatted))
                }
                return
            default:
                break
            }
        }
        switch keyCode {
        case 53: // Esc
            onComplete?(nil)
            return
        case 48: // Tab -> lock selection and show action bar (or toggle loupe)
            if mode == .area, let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                isDragging = false
                showActionBar(for: rect)
                needsDisplay = true
            } else {
                loupeEnabled.toggle()
                needsDisplay = true
            }
            return
        case 36, 76: // Return / Enter
            if mode.isWindowSelection {
                if let win = hoveredWindow {
                    let crop = (win.owningApplication?.bundleIdentifier == "com.apple.dock" && win.windowLayer == 20) ? hoveredWindowEffectiveFrame : nil
                    onComplete?(.window(win, screen, crop))
                } else if let first = selectableTargets().first {
                    onComplete?(.window(first.window, screen, first.cropOverride))
                }
            } else if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                if showingActionBar {
                    hideActionBar()
                    onComplete?(.rectAction(rect, screen, frozenImage, .edit))
                } else {
                    onComplete?(.rect(rect, screen, frozenImage))
                }
            }
            return
        case 8 where showingActionBar: // C -> Copy
            if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .copy))
            }
            return
        case 14 where showingActionBar: // E -> Edit
            if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .edit))
            }
            return
        case 35 where showingActionBar: // P -> Pin
            if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .pin))
            }
            return
        case 31 where showingActionBar: // O -> OCR
            if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .ocr))
            }
            return
        case 1 where showingActionBar: // S -> Save (when selection is finished)
            if let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 {
                hideActionBar()
                onComplete?(.rectAction(rect, screen, frozenImage, .save))
            }
            return
        case 37: // L -> toggle loupe
            loupeEnabled.toggle()
            needsDisplay = true
            return
        case 6: // Z -> 10x zoom hold
            zoom10xActive = true
            needsDisplay = true
            return
        case 49: // Space -> move selection origin while dragging
            spaceMoveActive = true
            return
        case 123, 0: // Left / A
            nudge(dx: -1, dy: 0)
        case 124, 2: // Right / D
            nudge(dx: 1, dy: 0)
        case 126, 13: // Up / W
            nudge(dx: 0, dy: -1)
        case 125, 1: // Down / S
            nudge(dx: 0, dy: 1)
        default:
            break
        }
    }

    override func keyUp(with event: NSEvent) {
        let keyCode = Int(event.keyCode)
        if keyCode == 6 { // Z
            zoom10xActive = false
            needsDisplay = true
        } else if keyCode == 49 { // Space
            spaceMoveActive = false
        }
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        cursorPt.x = max(0, min(bounds.width, cursorPt.x + dx))
        cursorPt.y = max(0, min(bounds.height, cursorPt.y + dy))
        virtualCursor = cursorPt
        if isDragging {
            dragCurrent = cursorPt
        }
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Draw frozen screenshot (or 10x zoomed around cursor when Z is held)
        ctx.saveGState()
        if zoom10xActive {
            let zoom: CGFloat = 10.0
            ctx.translateBy(x: cursorPt.x, y: cursorPt.y)
            ctx.scaleBy(x: zoom, y: zoom)
            ctx.translateBy(x: -cursorPt.x, y: -cursorPt.y)
            ctx.interpolationQuality = .none
        }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(frozenImage, in: bounds)
        ctx.restoreGState()

        // Dim overlay outside selection or hovered window
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.36).cgColor)

        if mode.isWindowSelection, let win = hoveredWindow {
            let effFrame = hoveredWindowEffectiveFrame ?? win.frame
            let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
            let localWinRect = CGRect(
                x: effFrame.minX - screen.frame.minX,
                y: effFrame.minY - (primaryMaxY - screen.frame.maxY),
                width: effFrame.width,
                height: effFrame.height
            )
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(localWinRect)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)

            ctx.setStrokeColor(mode == .recordWindow ? NSColor.systemRed.cgColor : NSColor.systemBlue.cgColor)
            ctx.setLineWidth(3)
            ctx.stroke(localWinRect)

            let rawApp = win.owningApplication?.applicationName
            let title: String
            if win.owningApplication?.bundleIdentifier == "com.apple.dock" && win.windowLayer == 20 {
                title = "Dock"
            } else if win.title == "Menubar" || win.windowLayer == 24 {
                title = "Menu Bar"
            } else if win.owningApplication?.bundleIdentifier == "com.apple.notificationcenterui" || win.windowLayer == -2147483601 {
                let suffix = (win.title ?? "").components(separatedBy: ":").last ?? ""
                title = suffix.isEmpty ? "Widget" : "Widget • \(suffix)"
            } else {
                title = rawApp ?? win.title ?? "Window"
            }
            let actionPrefix = mode == .recordWindow ? "Record: " : ""
            drawBadge(
                text: "\(actionPrefix)\(title) • \(Int(effFrame.width))×\(Int(effFrame.height))",
                near: CGPoint(x: max(10, localWinRect.minX + 10), y: max(28, min(bounds.height - 28, localWinRect.minY + 10))),
                in: ctx
            )
        } else if let sel = currentSelectionRect() {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(sel)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)

            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(sel)

            let scale = screen.backingScaleFactor
            let pxW = Int(round(sel.width * scale))
            let pxH = Int(round(sel.height * scale))
            let badgeText = "\(pxW) × \(pxH)"
            drawBadge(
                text: badgeText,
                near: CGPoint(x: sel.maxX - 4, y: sel.maxY + 24),
                in: ctx
            )
        } else {
            ctx.fill(bounds)
            // Crosshair guides
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.move(to: CGPoint(x: cursorPt.x, y: 0))
            ctx.addLine(to: CGPoint(x: cursorPt.x, y: bounds.height))
            ctx.move(to: CGPoint(x: 0, y: cursorPt.y))
            ctx.addLine(to: CGPoint(x: bounds.width, y: cursorPt.y))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            let modeHint: String
            switch mode {
            case .area, .addCapture: modeHint = "Drag to capture • L: Loupe • Z: 10× Zoom • ⌘: Slow • ⇧: Square"
            case .scrolling: modeHint = "Drag region to Scrolling Capture"
            case .ocr: modeHint = "Drag region for Instant OCR & QR"
            case .record: modeHint = "Drag region to Screen Record"
            case .window: modeHint = "Click any Window • ↩: Active Window • ⎋: Cancel"
            case .recordWindow: modeHint = "Click Window to Screen Record • ↩: Active • ⎋: Cancel"
            case .eyedropper: modeHint = "Click pixel to copy color • Space: Format • ⎋: Cancel"
            }
            drawBadge(text: modeHint, near: CGPoint(x: cursorPt.x + 18, y: cursorPt.y + 24), in: ctx)
        }

        ctx.restoreGState()

        if loupeEnabled {
            drawLoupe(in: ctx)
        }
        if mode == .eyedropper, let sample = currentEyedropperSample() {
            drawEyedropperHUD(sample: sample, in: ctx)
        }
    }

    private func hideActionBar() {
        showingActionBar = false
        actionBarContainer?.removeFromSuperview()
        actionBarContainer = nil
    }

    private var safeTopMargin: CGFloat {
        let menuAndNotch = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        return max(16, menuAndNotch + 12)
    }

    private var safeBottomMargin: CGFloat {
        let dockBottom = max(0, screen.visibleFrame.minY - screen.frame.minY)
        return max(14, dockBottom + 12)
    }

    private func showActionBar(for rect: CGRect) {
        hideActionBar()
        showingActionBar = true
        let barW: CGFloat = 560
        let barH: CGFloat = 40
        let barX = max(12, min(bounds.width - barW - 12, rect.midX - barW / 2))
        let maxBarY = max(safeTopMargin, bounds.height - safeBottomMargin - barH)
        let belowY = rect.maxY + 12
        // Always prefer below-center of selection; if near bottom edge, tuck inside bottom-center cleanly below notch
        let barY: CGFloat
        if belowY <= maxBarY {
            barY = max(safeTopMargin, belowY)
        } else {
            barY = max(safeTopMargin, min(maxBarY, rect.maxY - barH - 14))
        }

        let bg = NSVisualEffectView(frame: NSRect(x: barX, y: barY, width: barW, height: barH))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        let specs: [(title: String, tip: String, symbol: String, tag: Int, accent: Bool)] = [
            ("Edit", "Open in Editor (↩ or E)", "pencil", 0, true),
            ("⌘C", "Copy to Clipboard (⌘C)", "doc.on.clipboard", 1, false),
            ("⌘S", "Save to Folder (⌘S)", "square.and.arrow.down", 2, false),
            ("Pin", "Pin Floating Window (⌘P)", "pin.fill", 3, false),
            ("OCR", "Extract Text & QR (O)", "text.viewfinder", 4, false),
            ("Scroll", "Scrolling Capture", "scroll", 5, false),
            ("Rec", "Record Region", "record.circle", 6, false)
        ]

        let stack = NSStackView(frame: bg.bounds.insetBy(dx: 8, dy: 5))
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.distribution = .fillEqually
        stack.autoresizingMask = [.width, .height]

        for spec in specs {
            let btn = NSButton(title: spec.title, target: self, action: #selector(quickActionClicked(_:)))
            btn.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.tip)
            btn.imagePosition = .imageLeading
            btn.toolTip = spec.tip
            btn.tag = spec.tag
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            if spec.accent { btn.bezelColor = .controlAccentColor }
            stack.addArrangedSubview(btn)
        }

        bg.addSubview(stack)
        addSubview(bg)
        actionBarContainer = bg
    }

    @objc private func quickActionClicked(_ sender: NSButton) {
        guard let rect = currentSelectionRect(), rect.width >= 4, rect.height >= 4 else { return }
        let actions: [SelectionQuickAction] = [.edit, .copy, .save, .pin, .ocr, .scroll, .record]
        let action = actions[max(0, min(actions.count - 1, sender.tag))]
        hideActionBar()
        onComplete?(.rectAction(rect, screen, frozenImage, action))
    }

    private func currentEyedropperSample() -> (info: PixelColorInfo, formatted: String, formatName: String)? {
        guard let buf = bitmapBuffer else { return nil }
        let scale = screen.backingScaleFactor
        let pxX = max(0, min(buf.width - 1, Int(round(cursorPt.x * scale))))
        let pxY = max(0, min(buf.height - 1, Int(round(cursorPt.y * scale))))
        let info = buf.pixel(x: pxX, y: pxY)

        let formats: [(String, String)] = [
            ("HEX", info.hexWithHash),
            ("RGB", info.rgbString),
            ("OKLCH", info.oklchString),
            ("Swift", String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", Double(info.r)/255.0, Double(info.g)/255.0, Double(info.b)/255.0)),
            ("CSS", info.oklchString)
        ]
        let chosen = formats[eyedropperFormatIndex % formats.count]
        return (info, chosen.1, chosen.0)
    }

    private func drawEyedropperHUD(sample: (info: PixelColorInfo, formatted: String, formatName: String), in ctx: CGContext) {
        let loupeX = min(bounds.width - 152, cursorPt.x + 22)
        let loupeY = max(16, cursorPt.y - 158)
        let text = "[\(sample.formatName)] \(sample.formatted)  (Space: switch)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let pillW = sz.width + 44
        let pillH: CGFloat = 28
        let px = max(8, min(bounds.width - pillW - 8, loupeX))
        let py = min(bounds.height - pillH - 8, loupeY + 144)
        let pill = CGRect(x: px, y: py, width: pillW, height: pillH)

        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.84).cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.fillPath()

        let swatch = CGRect(x: pill.minX + 8, y: pill.midY - 8, width: 16, height: 16)
        ctx.setFillColor(sample.info.nsColor.cgColor)
        ctx.addPath(CGPath(roundedRect: swatch, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(swatch)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(at: CGPoint(x: swatch.maxX + 8, y: pill.minY + 6), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private func drawBadge(text: String, near pt: CGPoint, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        let pillW = size.width + padX * 2
        let pillH = size.height + padY * 2
        let clampedX = max(8, min(bounds.width - pillW - 8, pt.x))
        let maxY = max(safeTopMargin, bounds.height - pillH - safeBottomMargin)
        let clampedY = max(safeTopMargin, min(maxY, pt.y))
        let pill = CGRect(x: clampedX, y: clampedY, width: pillW, height: pillH)

        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.78).cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        ns.draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + padY), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private func drawLoupe(in ctx: CGContext) {
        let loupeSize: CGFloat = 136
        let samplePx: CGFloat = 17
        let scale = screen.backingScaleFactor
        let imgPt = CGPoint(x: cursorPt.x * scale, y: cursorPt.y * scale)
        let cropRect = CGRect(
            x: imgPt.x - samplePx / 2,
            y: imgPt.y - samplePx / 2,
            width: samplePx,
            height: samplePx
        ).intersection(CGRect(x: 0, y: 0, width: frozenImage.width, height: frozenImage.height))

        let originX = min(bounds.width - loupeSize - 16, cursorPt.x + 22)
        let originY = max(16, cursorPt.y - loupeSize - 22)
        let loupeRect = CGRect(x: originX, y: originY, width: loupeSize, height: loupeSize)

        if let cropped = frozenImage.cropping(to: cropRect) {
            ctx.saveGState()
            ctx.addEllipse(in: loupeRect)
            ctx.clip()
            ctx.translateBy(x: loupeRect.minX, y: loupeRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .none
            ctx.draw(cropped, in: CGRect(origin: .zero, size: loupeRect.size))
            ctx.restoreGState()
        }

        // Pixel grid overlay
        ctx.saveGState()
        ctx.addEllipse(in: loupeRect)
        ctx.clip()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.5)
        let step = loupeSize / samplePx
        for i in 1..<Int(samplePx) {
            let offset = CGFloat(i) * step
            ctx.move(to: CGPoint(x: loupeRect.minX + offset, y: loupeRect.minY))
            ctx.addLine(to: CGPoint(x: loupeRect.minX + offset, y: loupeRect.maxY))
            ctx.move(to: CGPoint(x: loupeRect.minX, y: loupeRect.minY + offset))
            ctx.addLine(to: CGPoint(x: loupeRect.maxX, y: loupeRect.minY + offset))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Center pixel highlight
        let cell = loupeSize / samplePx
        ctx.setStrokeColor(NSColor.systemYellow.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(CGRect(x: loupeRect.midX - cell / 2, y: loupeRect.midY - cell / 2, width: cell, height: cell))

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(2.5)
        ctx.strokeEllipse(in: loupeRect)
    }
}
