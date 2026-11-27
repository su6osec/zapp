import Cocoa
import ScreenCaptureKit
import Accelerate

@MainActor
final class ScrollingStitcher {
    private let screen: NSScreen
    private let regionRect: CGRect // top-left local screen coordinates
    private var isRunning = false
    private var frames: [CGImage] = []
    private var seamOffsets: [Int] = [] // overlapping vertical pixel shift for each consecutive frame
    private var stitchAnchors: [Int] = [] // row in prevFrame up to which we keep before splicing nextFrame
    private var totalHeightPx: Int = 0
    private var controlPanel: ScrollingControlPanel?
    private var highlightWindow: ScrollingRegionHighlightWindow?
    private let maxTotalHeightPx = 200_000

    init(screen: NSScreen, regionRect: CGRect) {
        self.screen = screen
        self.regionRect = regionRect
    }

    func start(completion: @escaping (CGImage?) -> Void) {
        if !CGPreflightPostEventAccess() && !AXIsProcessTrusted() {
            CGRequestPostEventAccess()
            ToastHUD.shared.show(
                message: "Accessibility Permission Needed",
                symbol: "exclamationmark.triangle.fill",
                subtitle: "Enable Zapp in Privacy & Security → Device Control / Accessibility."
            )
            completion(nil)
            return
        }

        isRunning = true
        suppressHotCorners(true)

        let highlight = ScrollingRegionHighlightWindow(screen: screen, regionRect: regionRect)
        highlight.orderFrontRegardless()
        self.highlightWindow = highlight

        let panel = ScrollingControlPanel(screen: screen, regionRect: regionRect) { [weak self] in
            self?.isRunning = false
        }
        panel.show()
        self.controlPanel = panel

        // Move cursor into the target region and yield focus back to the underlying app
        let centerGlobal = globalTopLeftPoint(for: CGPoint(x: regionRect.midX, y: regionRect.midY))
        CGWarpMouseCursorPosition(centerGlobal)
        NSApp.deactivate()

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)

            var captureError: Error?
            do {
                let firstFrame = try await captureRegionFrame()
                frames.append(firstFrame)
                totalHeightPx = firstFrame.height
                panel.updateHeight(totalHeightPx)

                var consecutiveIdentical = 0
                let stepPixels: Int32 = AppSettings.shared.reverseScrollDirection ? 140 : -140

                while isRunning && totalHeightPx < maxTotalHeightPx {
                    // Keep cursor inside target scrollable view (unless user moved mouse to Stop button)
                    let currentMouse = NSEvent.mouseLocation
                    let stopFrame = panel.frame
                    if !NSMouseInRect(currentMouse, stopFrame.insetBy(dx: -16, dy: -16), false) {
                        CGWarpMouseCursorPosition(centerGlobal)
                    }

                    await Task.detached(priority: .userInitiated) {
                        Self.injectSmoothScroll(totalDeltaPixels: stepPixels, at: centerGlobal)
                    }.value
                    try await Task.sleep(nanoseconds: 280_000_000)
                    guard isRunning else { break }

                    let nextFrame = try await captureRegionFrame()
                    guard let prevFrame = frames.last else { break }

                    let match = await Task.detached(priority: .userInitiated) {
                        Self.findVerticalShift(prev: prevFrame, next: nextFrame)
                    }.value
                    if let match {
                        if match.shift == 0 {
                            consecutiveIdentical += 1
                            if consecutiveIdentical >= 3 {
                                break
                            }
                        } else {
                            consecutiveIdentical = 0
                            frames.append(nextFrame)
                            seamOffsets.append(match.shift)
                            stitchAnchors.append(match.anchorBottom)
                            totalHeightPx += match.shift
                            panel.updateHeight(totalHeightPx)
                        }
                    } else {
                        // Fallback: append non-overlapping estimate
                        consecutiveIdentical = 0
                        let fallbackShift = max(1, Int(Double(nextFrame.height) * 0.7))
                        frames.append(nextFrame)
                        seamOffsets.append(fallbackShift)
                        stitchAnchors.append(nextFrame.height)
                        totalHeightPx += fallbackShift
                        panel.updateHeight(totalHeightPx)
                    }
                }
            } catch {
                captureError = error
            }

            let capturedFrames = self.frames
            let capturedOffsets = self.seamOffsets
            let maxH = self.maxTotalHeightPx

            self.suppressHotCorners(false)
            self.highlightWindow?.orderOut(nil)
            self.highlightWindow = nil
            self.controlPanel?.orderOut(nil)
            self.controlPanel = nil

            let stitched = await Task.detached(priority: .userInitiated) {
                Self.stitchAllFrames(frames: capturedFrames, seamOffsets: capturedOffsets, maxTotalHeightPx: maxH)
            }.value

            if stitched == nil, let captureError {
                ToastHUD.shared.show(
                    message: "Scrolling Capture Failed",
                    symbol: "exclamationmark.triangle.fill",
                    subtitle: captureError.localizedDescription
                )
            }
            completion(stitched)
        }
    }

    private func globalTopLeftPoint(for localPt: CGPoint) -> CGPoint {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        return CGPoint(
            x: screen.frame.minX + localPt.x,
            y: (primaryMaxY - screen.frame.maxY) + localPt.y
        )
    }

    private func captureRegionFrame() async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(domain: "ZappScroll", code: 1, userInfo: [NSLocalizedDescriptionKey: "Display not found."])
        }

        // Exclude Zapp's control/highlight windows so they never appear in stitched frames
        let excludedApps = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.sourceRect = regionRect
        config.width = max(2, Int(regionRect.width * scale))
        config.height = max(2, Int(regionRect.height * scale))
        config.showsCursor = false
        config.scalesToFit = true

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private nonisolated static func injectSmoothScroll(totalDeltaPixels: Int32, at point: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
        // Post 2 smooth pixel scroll pulses so WebKit, Electron, and AppKit scroll views all respond reliably
        let half = totalDeltaPixels / 2
        for pulse in [half, totalDeltaPixels - half] {
            if let scroll = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 1,
                wheel1: pulse,
                wheel2: 0,
                wheel3: 0
            ) {
                scroll.location = point
                scroll.post(tap: .cghidEventTap)
            }
            usleep(22_000)
        }
    }

    private struct SeamMatch {
        let shift: Int
        let anchorBottom: Int
    }

    /// Uses Accelerate (vDSP) row-wise luma vector matching on the highest-detail band to find the vertical scroll shift.
    private nonisolated static func findVerticalShift(prev: CGImage, next: CGImage) -> SeamMatch? {
        let w = min(prev.width, next.width)
        let h = min(prev.height, next.height)
        guard w > 16, h > 60 else { return nil }

        let prevRows = rowLumaSignatures(image: prev, width: w, height: h)
        let nextRows = rowLumaSignatures(image: next, width: w, height: h)
        guard prevRows.count == h, nextRows.count == h else { return nil }

        // Check if the content region [15%..85%] did not move at all
        let bandStart = Int(Double(h) * 0.15)
        let bandLen = max(16, Int(Double(h) * 0.70))
        let zeroMSE = bandMSE(a: prevRows, startA: bandStart, b: nextRows, startB: bandStart, rows: bandLen)
        if zeroMSE < 1.2 {
            return SeamMatch(shift: 0, anchorBottom: h)
        }

        // Select a high-variance anchor band inside [22%..78%] so blank margins and sticky bars don't cause false matches
        let anchorHeight = min(56, max(20, h / 6))
        let searchMin = Int(Double(h) * 0.22)
        let searchMax = max(searchMin + 1, Int(Double(h) * 0.78) - anchorHeight)

        var templateStart = searchMax
        var bestVariance: Float = -1
        for y in stride(from: searchMin, through: searchMax, by: 4) {
            let v = bandVariance(rows: prevRows, start: y, count: anchorHeight)
            if v > bestVariance {
                bestVariance = v
                templateStart = y
            }
        }

        var bestShift = 0
        var bestError = Float.greatestFiniteMagnitude
        let minCandidateY = max(0, Int(Double(h) * 0.04))

        if templateStart > minCandidateY {
            for candidateY in minCandidateY..<templateStart {
                let err = bandMSE(a: prevRows, startA: templateStart, b: nextRows, startB: candidateY, rows: anchorHeight)
                if err < bestError {
                    bestError = err
                    bestShift = templateStart - candidateY
                }
            }
        }

        if bestError < 220.0, bestShift >= 6 {
            return SeamMatch(shift: bestShift, anchorBottom: templateStart + anchorHeight)
        }
        return nil
    }

    private nonisolated static func rowLumaSignatures(image: CGImage, width: Int, height: Int) -> [[Float]] {
        let bpr = width * 4
        var raw = [UInt8](repeating: 0, count: height * bpr)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &raw,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bpr,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let sampleCols = max(1, width / 4)
        var rows: [[Float]] = []
        rows.reserveCapacity(height)
        for y in 0..<height {
            var row = [Float](repeating: 0, count: sampleCols)
            let base = y * bpr
            for c in 0..<sampleCols {
                let idx = base + c * 16
                row[c] = 0.299 * Float(raw[idx]) + 0.587 * Float(raw[idx + 1]) + 0.114 * Float(raw[idx + 2])
            }
            rows.append(row)
        }
        return rows
    }

    private nonisolated static func bandVariance(rows: [[Float]], start: Int, count: Int) -> Float {
        var totalDiff: Float = 0
        let end = min(rows.count - 1, start + count)
        guard end > start else { return 0 }
        for r in start..<end {
            var distSq: Float = 0
            vDSP_distancesq(rows[r], 1, rows[r + 1], 1, &distSq, vDSP_Length(rows[r].count))
            totalDiff += distSq / Float(max(1, rows[r].count))
        }
        return totalDiff
    }

    private nonisolated static func bandMSE(a: [[Float]], startA: Int, b: [[Float]], startB: Int, rows: Int) -> Float {
        guard rows > 0, startA >= 0, startB >= 0,
              startA + rows <= a.count, startB + rows <= b.count else {
            return Float.greatestFiniteMagnitude
        }
        let stepRow = max(1, rows / 16)
        var totalSq: Float = 0
        var samples = 0
        var r = 0
        while r < rows {
            let rowA = a[startA + r]
            let rowB = b[startB + r]
            var distSq: Float = 0
            vDSP_distancesq(rowA, 1, rowB, 1, &distSq, vDSP_Length(rowA.count))
            totalSq += distSq / Float(max(1, rowA.count))
            samples += 1
            r += stepRow
        }
        return totalSq / Float(max(1, samples))
    }

    private nonisolated static func stitchAllFrames(frames: [CGImage], seamOffsets: [Int], maxTotalHeightPx: Int) -> CGImage? {
        guard let first = frames.first else { return nil }
        if frames.count == 1 { return first }

        let width = first.width
        let cappedHeight = min(maxTotalHeightPx, first.height + seamOffsets.reduce(0, +))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: width,
                height: cappedHeight,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return first }

        ctx.translateBy(x: 0, y: CGFloat(cappedHeight))
        ctx.scaleBy(x: 1, y: -1)

        var yCursor: CGFloat = 0
        ctx.saveGState()
        ctx.translateBy(x: 0, y: yCursor + CGFloat(first.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(first, in: CGRect(x: 0, y: 0, width: width, height: first.height))
        ctx.restoreGState()
        yCursor += CGFloat(first.height)

        for i in 1..<frames.count {
            let frame = frames[i]
            let shift = i - 1 < seamOffsets.count ? seamOffsets[i - 1] : frame.height
            let clampedShift = min(shift, frame.height, max(0, cappedHeight - Int(yCursor)))
            guard clampedShift > 0 else { continue }
            let cropY = max(0, frame.height - clampedShift)
            let sliceRect = CGRect(x: 0, y: cropY, width: frame.width, height: clampedShift)
            if let slice = frame.cropping(to: sliceRect) {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: yCursor + CGFloat(clampedShift))
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(slice, in: CGRect(x: 0, y: 0, width: width, height: clampedShift))
                ctx.restoreGState()
                yCursor += CGFloat(clampedShift)
            }
        }

        return ctx.makeImage() ?? first
    }

    // MARK: - Hot Corner Suppression

    private var savedCornerValues: [String: Any] = [:]

    private func suppressHotCorners(_ suppress: Bool) {
        let keys = ["wvous-tl-corner", "wvous-tr-corner", "wvous-bl-corner", "wvous-br-corner"]
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        if suppress {
            savedCornerValues.removeAll()
            for key in keys {
                if let val = dockDefaults?.object(forKey: key) {
                    savedCornerValues[key] = val
                }
                dockDefaults?.set(0, forKey: key)
            }
        } else {
            for key in keys {
                if let old = savedCornerValues[key] {
                    dockDefaults?.set(old, forKey: key)
                }
            }
            savedCornerValues.removeAll()
        }
    }
}

private final class ScrollingRegionHighlightWindow: NSWindow {
    init(screen: NSScreen, regionRect: CGRect) {
        let winRect = NSRect(
            x: screen.frame.minX + regionRect.minX - 2,
            y: screen.frame.maxY - regionRect.maxY - 2,
            width: regionRect.width + 4,
            height: regionRect.height + 4
        )
        super.init(contentRect: winRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: winRect.size))
        view.wantsLayer = true
        view.layer?.borderColor = NSColor.systemGreen.cgColor
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = 4
        contentView = view
    }
}

private final class ScrollingControlPanel: NSPanel {
    private let label = NSTextField(labelWithString: "Scrolling…")
    private let onStop: () -> Void

    init(screen: NSScreen, regionRect: CGRect, onStop: @escaping () -> Void) {
        self.onStop = onStop
        let w: CGFloat = 290
        let h: CGFloat = 44
        // Place Stop pill above or below the capture region so it never blocks scrolling
        let topY = screen.frame.maxY - regionRect.minY + 12
        let botY = screen.frame.maxY - regionRect.maxY - h - 12
        let y = (topY + h <= screen.visibleFrame.maxY) ? topY : max(screen.visibleFrame.minY + 12, botY)
        let x = max(screen.visibleFrame.minX + 12, min(screen.visibleFrame.maxX - w - 12, screen.frame.minX + regionRect.midX - w / 2))
        let rect = NSRect(x: x, y: y, width: w, height: h)

        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12

        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false

        let stopBtn = NSButton(title: "Stop & Finish", target: self, action: #selector(stopClicked))
        stopBtn.bezelStyle = .rounded
        stopBtn.controlSize = .small
        stopBtn.bezelColor = .systemRed
        stopBtn.translatesAutoresizingMaskIntoConstraints = false

        bg.addSubview(label)
        bg.addSubview(stopBtn)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
            stopBtn.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            stopBtn.centerYAnchor.constraint(equalTo: bg.centerYAnchor)
        ])
        contentView = bg
    }

    func show() { orderFrontRegardless() }

    func updateHeight(_ px: Int) {
        label.stringValue = "Scrolling… \(px) px"
    }

    @objc private func stopClicked() { onStop() }
}
