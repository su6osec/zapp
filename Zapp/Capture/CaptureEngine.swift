import Cocoa
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class CaptureEngine {
    static let shared = CaptureEngine()

    private(set) var history: [ZappDocumentSnapshot] = []
    private var activeOverlay: AreaOverlayController?
    private(set) var activeRecorder: ScreenRecorder?
    private var activeStitcher: ScrollingStitcher?
    private var previewPanel: PreviewThumbnailPanel?
    private var openEditorWindows: [EditorWindowController] = []

    private init() {}

    var activeEditor: EditorWindowController? {
        if let key = NSApp.keyWindow?.windowController as? EditorWindowController {
            return key
        }
        return openEditorWindows.last
    }

    func bringEditorToFrontOrOpenLatest() {
        if let editor = activeEditor {
            editor.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let latest = history.first {
            openSnapshotInEditor(latest)
            return
        }
        SettingsWindowController.shared.show()
    }

    func registerEditor(_ controller: EditorWindowController) {
        if !openEditorWindows.contains(where: { $0 === controller }) {
            openEditorWindows.append(controller)
        }
        NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
    }

    func unregisterEditor(_ controller: EditorWindowController) {
        openEditorWindows.removeAll { $0 === controller }
        NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
    }

    var hasOpenEditors: Bool { !openEditorWindows.isEmpty }

    // MARK: - History Stack

    func saveToHistory(_ snapshot: ZappDocumentSnapshot) {
        if let idx = history.firstIndex(where: { $0.id == snapshot.id }) {
            history[idx] = snapshot
        } else {
            history.insert(snapshot, at: 0)
            if history.count > 25 {
                history = Array(history.prefix(25))
            }
        }
    }

    func restoreLatestFromHistory() {
        guard let snap = history.first else {
            ToastHUD.shared.show(message: "History Empty", symbol: "clock.arrow.circlepath")
            return
        }
        openSnapshotInEditor(snap)
    }

    func openSnapshotInEditor(_ snapshot: ZappDocumentSnapshot) {
        guard let nsImg = NSImage(data: snapshot.baseImagePNG),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let editor = EditorWindowController(
            cgImage: cg,
            sourceAppName: snapshot.sourceAppName,
            snapshot: snapshot
        )
        registerEditor(editor)
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Capture Entry Points

    func captureArea() {
        beginOverlayCapture(mode: .area)
    }

    func captureWindow() {
        beginOverlayCapture(mode: .window)
    }

    func captureScrolling() {
        beginOverlayCapture(mode: .scrolling)
    }

    func captureOCRArea() {
        beginOverlayCapture(mode: .ocr)
    }

    func captureColorEyedropper() {
        beginOverlayCapture(mode: .eyedropper)
    }

    func openImageInEditor(_ cgImage: CGImage, sourceAppName: String) {
        openEditorDirectly(cgImage: cgImage, sourceAppName: sourceAppName)
    }

    func captureQuickRecord() {
        if let activeRecorder {
            if activeRecorder.isRecording {
                activeRecorder.stopRecording()
            }
            return
        }
        // Ask what to record instead of guessing: the pill offers Full Screen / Window / Area
        // plus the mic, audio, countdown and quality toggles before anything starts.
        RecordingSourcePill.shared.show { [weak self] source in
            guard let self else { return }
            switch source {
            case .fullScreen:
                self.captureRecordFullscreen()
            case .window:
                self.beginOverlayCapture(mode: .recordWindow)
            case .area:
                self.beginOverlayCapture(mode: .record)
            }
        }
    }

    func captureRecordWindow() {
        if let activeRecorder {
            activeRecorder.stopRecording()
            self.activeRecorder = nil
            return
        }
        beginOverlayCapture(mode: .recordWindow)
    }

    func captureRecordFullscreen() {
        if let activeRecorder {
            activeRecorder.stopRecording()
            self.activeRecorder = nil
            return
        }
        let screen = activeCursorScreen()
        startScreenRecording(screen: screen, regionRect: CGRect(origin: .zero, size: screen.frame.size))
    }

    private func startScreenRecording(screen: NSScreen, regionRect: CGRect) {
        let recorder = ScreenRecorder()
        self.activeRecorder = recorder
        recorder.startRecording(screen: screen, regionRect: regionRect) { [weak self] url in
            self?.activeRecorder = nil
            if let url {
                if url.pathExtension.lowercased() == "mp4" && AppSettings.shared.showVideoTrimmerAfterRecord {
                    VideoTrimmerWindowController.show(url: url)
                } else {
                    ToastHUD.shared.show(message: "Recording Saved", subtitle: url.lastPathComponent)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }

    func addCaptureOntoActiveEditor() {
        guard activeEditor != nil else {
            captureArea()
            return
        }
        beginOverlayCapture(mode: .addCapture)
    }

    func captureFullscreen() {
        Task {
            do {
                let screen = activeCursorScreen()
                let (cg, _, appName) = try await grabDisplayFreeze(screen: screen)
                presentCapturedImage(cg, sourceAppName: appName)
            } catch {
                handleCaptureError(error)
            }
        }
    }

    func repeatLastArea() {
        guard let lastRect = AppSettings.shared.lastAreaRect else {
            captureArea()
            return
        }
        Task {
            do {
                let screen = activeCursorScreen()
                let (frozen, _, appName) = try await grabDisplayFreeze(screen: screen)
                let scale = screen.backingScaleFactor
                let crop = CGRect(
                    x: lastRect.origin.x * scale,
                    y: lastRect.origin.y * scale,
                    width: lastRect.width * scale,
                    height: lastRect.height * scale
                ).intersection(CGRect(x: 0, y: 0, width: frozen.width, height: frozen.height))
                if let cropped = frozen.cropping(to: crop) {
                    presentCapturedImage(cropped, sourceAppName: appName)
                } else {
                    captureArea()
                }
            } catch {
                handleCaptureError(error)
            }
        }
    }

    func loadFromClipboard() {
        if let cg = ExportManager.imageFromClipboard() {
            presentCapturedImage(cg, sourceAppName: "Clipboard")
            return
        }
        ToastHUD.shared.show(message: "No Image on Clipboard", symbol: "doc.on.clipboard")
    }

    func openFile(url: URL) {
        guard let nsImg = NSImage(contentsOf: url),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            ToastHUD.shared.show(message: "Unable to Open Image", symbol: "xmark.octagon.fill", subtitle: url.lastPathComponent)
            return
        }
        let editor = EditorWindowController(
            cgImage: cg,
            sourceAppName: url.deletingPathExtension().lastPathComponent,
            sourceFileURL: url
        )
        registerEditor(editor)
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openFilePanel() {
        let panel = NSOpenPanel()
        var types: [UTType] = [.png, .jpeg, .tiff, .heic, .gif, .bmp]
        if let webp = UTType("org.webmproject.webp") { types.append(webp) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            openFile(url: url)
        }
    }

    // MARK: - Core Capture Plumbing

    private func activeCursorScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        if let hit = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first {
            return hit
        }
        return NSScreen()
    }

    private func grabDisplayFreeze(screen: NSScreen) async throws -> (CGImage, [SCWindow], String) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(domain: "ZappCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display available."])
        }

        let excludedApps: [SCRunningApplication] = []
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = max(2, Int(screen.frame.width * scale))
        config.height = max(2, Int(screen.frame.height * scale))
        config.showsCursor = false
        config.scalesToFit = true

        let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Screen"
        return (cg, content.windows, appName)
    }

    private func beginOverlayCapture(mode: OverlaySelectionMode) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let screen = self.activeCursorScreen()
                let (frozen, windows, appName) = try await self.grabDisplayFreeze(screen: screen)
                let overlay = AreaOverlayController(
                    screen: screen,
                    frozenImage: frozen,
                    windows: windows,
                    mode: mode
                ) { [weak self] result in
                    guard let self else { return }
                    self.activeOverlay = nil
                    guard let result else { return }
                    self.handleOverlayResult(result, mode: mode, appName: appName)
                }
                self.activeOverlay = overlay
                overlay.show()
            } catch {
                self.handleCaptureError(error)
            }
        }
    }

    private func handleOverlayResult(_ result: AreaOverlayController.OverlayResult, mode: OverlaySelectionMode, appName: String) {
        switch result {
        case .rect(let localRect, let screen, let frozen):
            let scale = screen.backingScaleFactor
            let pixelCrop = CGRect(
                x: localRect.origin.x * scale,
                y: localRect.origin.y * scale,
                width: localRect.width * scale,
                height: localRect.height * scale
            ).intersection(CGRect(x: 0, y: 0, width: frozen.width, height: frozen.height))

            switch mode {
            case .area:
                AppSettings.shared.lastAreaRect = localRect
                if let cropped = frozen.cropping(to: pixelCrop) {
                    presentCapturedImage(cropped, sourceAppName: appName)
                }
            case .addCapture:
                if let cropped = frozen.cropping(to: pixelCrop), let editor = activeEditor {
                    editor.appendOverlayImage(cropped)
                }
            case .ocr:
                if let cropped = frozen.cropping(to: pixelCrop) {
                    runInstantOCR(on: cropped)
                }
            case .scrolling:
                let stitcher = ScrollingStitcher(screen: screen, regionRect: localRect)
                self.activeStitcher = stitcher
                stitcher.start { [weak self] stitched in
                    self?.activeStitcher = nil
                    if let stitched {
                        self?.presentCapturedImage(stitched, sourceAppName: "\(appName) Scroll")
                    }
                }
            case .record:
                startScreenRecording(screen: screen, regionRect: localRect)
            case .window, .recordWindow, .eyedropper:
                break
            }

        case .rectAction(let localRect, let screen, let frozen, let action):
            let scale = screen.backingScaleFactor
            let pixelCrop = CGRect(
                x: localRect.origin.x * scale,
                y: localRect.origin.y * scale,
                width: localRect.width * scale,
                height: localRect.height * scale
            ).intersection(CGRect(x: 0, y: 0, width: frozen.width, height: frozen.height))

            switch action {
            case .edit:
                AppSettings.shared.lastAreaRect = localRect
                if let cropped = frozen.cropping(to: pixelCrop) {
                    PersistentHistoryStore.shared.recordCapture(cgImage: cropped, sourceAppName: appName)
                    openEditorDirectly(cgImage: cropped, sourceAppName: appName)
                }
            case .copy:
                AppSettings.shared.lastAreaRect = localRect
                if let cropped = frozen.cropping(to: pixelCrop) {
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cropped,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    PersistentHistoryStore.shared.recordCapture(cgImage: output, sourceAppName: appName)
                    ExportManager.copyToClipboard(cgImage: output)
                    NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
                    ToastHUD.shared.show(message: "Copied to Clipboard")
                }
            case .save:
                AppSettings.shared.lastAreaRect = localRect
                if let cropped = frozen.cropping(to: pixelCrop) {
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cropped,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    PersistentHistoryStore.shared.recordCapture(cgImage: output, sourceAppName: appName)
                    if let url = try? ExportManager.saveToDefaultFolder(cgImage: output, sourceAppName: appName) {
                        NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
                        ToastHUD.shared.show(message: "Saved", subtitle: url.lastPathComponent)
                    }
                }
            case .pin:
                AppSettings.shared.lastAreaRect = localRect
                if let cropped = frozen.cropping(to: pixelCrop) {
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cropped,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    PersistentHistoryStore.shared.recordCapture(cgImage: output, sourceAppName: appName)
                    PinnedWindowController(cgImage: output).show()
                }
            case .ocr:
                if let cropped = frozen.cropping(to: pixelCrop) {
                    runInstantOCR(on: cropped)
                }
            case .scroll:
                let stitcher = ScrollingStitcher(screen: screen, regionRect: localRect)
                self.activeStitcher = stitcher
                stitcher.start { [weak self] stitched in
                    self?.activeStitcher = nil
                    if let stitched {
                        self?.presentCapturedImage(stitched, sourceAppName: "\(appName) Scroll")
                    }
                }
            case .record:
                startScreenRecording(screen: screen, regionRect: localRect)
            }

        case .eyedropperColor(let info, let formatted):
            ExportManager.copyTextToClipboard(formatted)
            NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
            ToastHUD.shared.show(message: "Color Copied", symbol: "eyedropper", subtitle: "\(formatted) • \(info.rgbString)")

        case .window(let scWindow, let screen, let cropOverride):
            let effectiveFrame = cropOverride ?? scWindow.frame
            if mode == .recordWindow {
                let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
                let localWinRect = CGRect(
                    x: effectiveFrame.minX - screen.frame.minX,
                    y: effectiveFrame.minY - (primaryMaxY - screen.frame.maxY),
                    width: effectiveFrame.width,
                    height: effectiveFrame.height
                ).intersection(CGRect(origin: .zero, size: screen.frame.size))
                if localWinRect.width >= 8 && localWinRect.height >= 8 {
                    startScreenRecording(screen: screen, regionRect: localWinRect)
                }
            } else {
                Task {
                    await captureSCWindow(scWindow, on: screen, cropOverride: cropOverride)
                }
            }
        }
    }

    private func captureSCWindow(_ window: SCWindow, on screen: NSScreen, cropOverride: CGRect?) async {
        do {
            // Keep target app focused before capture so macOS traffic light buttons (red/yellow/green)
            // appear vibrant rather than deactivated gray.
            if window.windowLayer == 0,
               let pid = window.owningApplication?.processID,
               pid != getpid(),
               let runningApp = NSRunningApplication(processIdentifier: pid) {
                if !runningApp.isActive {
                    runningApp.activate()
                    try? await Task.sleep(nanoseconds: 140_000_000)
                }
            }

            let mode = AppSettings.shared.windowCaptureMode
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = max(2, Int(window.frame.width * scale))
            config.height = max(2, Int(window.frame.height * scale))
            config.showsCursor = false
            config.backgroundColor = .clear
            config.ignoreShadowsSingleWindow = (mode != .transparentShadow)
            config.scalesToFit = true

            var rawCG = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            if let cropOverride {
                let cropPx = CGRect(
                    x: (cropOverride.minX - window.frame.minX) * scale,
                    y: (cropOverride.minY - window.frame.minY) * scale,
                    width: cropOverride.width * scale,
                    height: cropOverride.height * scale
                ).intersection(CGRect(x: 0, y: 0, width: rawCG.width, height: rawCG.height))
                if cropPx.width >= 4, cropPx.height >= 4, let cropped = rawCG.cropping(to: cropPx) {
                    rawCG = cropped
                }
            }

            let finalCG: CGImage
            switch mode {
            case .transparentShadow, .trimmedShadowless:
                finalCG = rawCG
            case .solidColor:
                finalCG = compositeWindow(rawCG, onSolidColor: CodableColor(hex: AppSettings.shared.windowSolidColorHex).nsColor)
            case .desktopWallpaper:
                finalCG = compositeWindowOnWallpaper(rawCG, screen: screen)
            }
            let appName: String
            if window.owningApplication?.bundleIdentifier == "com.apple.dock" && window.windowLayer == 20 {
                appName = "Dock"
            } else if window.title == "Menubar" || window.windowLayer == 24 {
                appName = "Menu Bar"
            } else if window.owningApplication?.bundleIdentifier == "com.apple.notificationcenterui" || window.windowLayer == -2147483601 {
                appName = "Widget"
            } else {
                appName = window.owningApplication?.applicationName ?? "Window"
            }
            presentCapturedImage(finalCG, sourceAppName: appName)
        } catch {
            handleCaptureError(error)
        }
    }

    private func compositeWindow(_ cg: CGImage, onSolidColor color: NSColor) -> CGImage {
        let pad = 64
        let w = cg.width + pad * 2
        let h = cg.height + pad * 2
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.draw(cg, in: CGRect(x: pad, y: pad, width: cg.width, height: cg.height))
        return ctx.makeImage() ?? cg
    }

    private func compositeWindowOnWallpaper(_ cg: CGImage, screen: NSScreen) -> CGImage {
        let pad = 72
        let w = cg.width + pad * 2
        let h = cg.height + pad * 2
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cg }

        if let wallURL = NSWorkspace.shared.desktopImageURL(for: screen),
           let wallNS = NSImage(contentsOf: wallURL),
           let wallCG = wallNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            // Aspect fill wallpaper
            let imgAspect = CGFloat(wallCG.width) / CGFloat(max(1, wallCG.height))
            let dstAspect = CGFloat(w) / CGFloat(max(1, h))
            var drawRect = CGRect(x: 0, y: 0, width: w, height: h)
            if imgAspect > dstAspect {
                let scaledW = CGFloat(h) * imgAspect
                drawRect = CGRect(x: (CGFloat(w) - scaledW) / 2, y: 0, width: scaledW, height: CGFloat(h))
            } else {
                let scaledH = CGFloat(w) / imgAspect
                drawRect = CGRect(x: 0, y: (CGFloat(h) - scaledH) / 2, width: CGFloat(w), height: scaledH)
            }
            ctx.draw(wallCG, in: drawRect)
        } else {
            ctx.setFillColor(NSColor.systemIndigo.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }

        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 32, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.draw(cg, in: CGRect(x: pad, y: pad, width: cg.width, height: cg.height))
        return ctx.makeImage() ?? cg
    }

    private func runInstantOCR(on cgImage: CGImage) {
        Task {
            do {
                let res = try await VisionEngine.recognizeTextAndBarcodes(in: cgImage)
                let output = !res.qrPayloads.isEmpty && res.formattedText.isEmpty
                    ? res.qrPayloads.joined(separator: "\n")
                    : res.formattedText
                if output.isEmpty {
                    ToastHUD.shared.show(message: "No Text or QR Found", symbol: "text.viewfinder")
                } else {
                    ExportManager.copyTextToClipboard(output)
                    ToastHUD.shared.show(
                        message: "OCR Copied to Clipboard",
                        symbol: "text.viewfinder",
                        subtitle: String(output.prefix(64))
                    )
                }
            } catch {
                ToastHUD.shared.show(message: "OCR Error", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
            }
        }
    }

    func presentCapturedImage(_ cgImage: CGImage, sourceAppName: String) {
        PersistentHistoryStore.shared.recordCapture(cgImage: cgImage, sourceAppName: sourceAppName)
        if AppSettings.shared.showPreviewThumbnail {
            previewPanel?.close()
            let screen = activeCursorScreen()
            let preview = PreviewThumbnailPanel(
                cgImage: cgImage,
                sourceAppName: sourceAppName,
                screen: screen,
                onOpenEditor: { [weak self] in
                    self?.previewPanel = nil
                    self?.openEditorDirectly(cgImage: cgImage, sourceAppName: sourceAppName)
                },
                onCopy: { [weak self] in
                    self?.previewPanel = nil
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cgImage,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    ExportManager.copyToClipboard(cgImage: output)
                    NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
                    ToastHUD.shared.show(message: "Copied to Clipboard")
                },
                onSave: { [weak self] in
                    self?.previewPanel = nil
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cgImage,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    if let url = try? ExportManager.saveToDefaultFolder(cgImage: output, sourceAppName: sourceAppName) {
                        NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
                        ToastHUD.shared.show(message: "Saved", subtitle: url.lastPathComponent)
                    }
                },
                onSaveAs: { [weak self] in
                    self?.previewPanel = nil
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cgImage,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    ExportManager.saveWithPanel(cgImage: output, sourceAppName: sourceAppName, parentWindow: nil)
                },
                onPin: { [weak self] in
                    self?.previewPanel = nil
                    let output = BackdropRenderer.roundedImageIfNeeded(
                        cgImage,
                        cornerRadius: AppSettings.shared.screenshotCornerRadius,
                        shadowRadius: AppSettings.shared.screenshotShadowRadius
                    )
                    let pin = PinnedWindowController(cgImage: output)
                    pin.show()
                },
                onOCR: { [weak self] in
                    self?.previewPanel = nil
                    self?.runInstantOCR(on: cgImage)
                },
                onAutoRedactEdit: { [weak self] in
                    self?.previewPanel = nil
                    let editor = EditorWindowController(cgImage: cgImage, sourceAppName: sourceAppName)
                    self?.registerEditor(editor)
                    editor.showWindow(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    editor.autoRedactSecrets()
                }
            )
            self.previewPanel = preview
            preview.show()
        } else {
            openEditorDirectly(cgImage: cgImage, sourceAppName: sourceAppName)
        }
    }

    private func openEditorDirectly(cgImage: CGImage, sourceAppName: String) {
        let editor = EditorWindowController(cgImage: cgImage, sourceAppName: sourceAppName)
        registerEditor(editor)
        editor.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func handleCaptureError(_ error: Error) {
        let msg = error.localizedDescription
        ToastHUD.shared.show(
            message: "Capture Permission Required",
            symbol: "exclamationmark.triangle.fill",
            subtitle: msg
        )
    }
}

// MARK: - Preview Thumbnail HUD

private final class PreviewThumbnailPanel: NSPanel {
    private let onOpenEditor: () -> Void
    private let onCopy: () -> Void
    private let onSave: () -> Void
    private let onSaveAs: () -> Void
    private let onPin: () -> Void
    private let onOCR: () -> Void
    private let onAutoRedactEdit: () -> Void

    private var dismissWorkItem: DispatchWorkItem?
    private var isMouseInside = false
    private var trackingArea: NSTrackingArea?

    init(
        cgImage: CGImage,
        sourceAppName: String,
        screen: NSScreen,
        onOpenEditor: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onSaveAs: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onOCR: @escaping () -> Void,
        onAutoRedactEdit: @escaping () -> Void
    ) {
        self.onOpenEditor = onOpenEditor
        self.onCopy = onCopy
        self.onSave = onSave
        self.onSaveAs = onSaveAs
        self.onPin = onPin
        self.onOCR = onOCR
        self.onAutoRedactEdit = onAutoRedactEdit

        let w: CGFloat = 480
        let h: CGFloat = 340
        let vf = screen.visibleFrame
        let rect = NSRect(
            x: round(vf.midX - w / 2),
            y: round(vf.midY - h / 2),
            width: w,
            height: h
        )
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 16
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        bg.translatesAutoresizingMaskIntoConstraints = false

        // Top Header (Info + Close)
        let infoLabel = NSTextField(labelWithString: "\(cgImage.width) × \(cgImage.height) • \(sourceAppName)")
        infoLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")!, target: self, action: #selector(closeClicked))
        closeBtn.isBordered = false
        closeBtn.contentTintColor = .secondaryLabelColor
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        // Clickable & Draggable Preview Image (low hugging & compression resistance so panel stays 480x340)
        let normalizedCG = ExportManager.normalizedSRGBImage(from: cgImage)
        let imgView = ClickablePreviewImageView()
        let rep = NSBitmapImageRep(cgImage: normalizedCG)
        let previewImg = NSImage(size: NSSize(width: normalizedCG.width, height: normalizedCG.height))
        previewImg.addRepresentation(rep)
        imgView.image = previewImg
        imgView.sourceCGImage = normalizedCG
        imgView.sourceAppName = sourceAppName
        imgView.toolTip = "Click to open Editor • Drag directly into Slack, Notes, Finder…"
        imgView.imageScaling = .scaleProportionallyUpOrDown
        imgView.imageAlignment = .alignCenter
        imgView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imgView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imgView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        imgView.setContentHuggingPriority(.defaultLow, for: .vertical)
        imgView.wantsLayer = true
        imgView.layer?.cornerRadius = 10
        imgView.layer?.masksToBounds = true
        imgView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        imgView.onClick = { [weak self] in self?.editClicked() }
        imgView.translatesAutoresizingMaskIntoConstraints = false

        // Bottom Smart Action Bar
        let copyBtn = makeActionButton(title: "⌘C", symbol: "doc.on.clipboard", tip: "Copy (⌘C)", action: #selector(copyClicked))
        let saveBtn = makeActionButton(title: "⌘S", symbol: "square.and.arrow.down", tip: "Save (⌘S)", action: #selector(saveClicked))

        let editBtn = makeActionButton(title: "Edit", symbol: "pencil", tip: "Open in Editor (↩ or E)", action: #selector(editClicked), prominent: true)
        let pinBtn = makeActionButton(title: "Pin", symbol: "pin.fill", tip: "Pin Floating Window", action: #selector(pinClicked))
        let ocrBtn = makeActionButton(title: "OCR", symbol: "text.viewfinder", tip: "Extract Text & QR", action: #selector(ocrClicked))
        let moreBtn = makeActionButton(title: "More ▾", symbol: "ellipsis.circle", tip: "More Actions", action: #selector(moreClicked(_:)))

        let btnRow = NSStackView(views: [copyBtn, saveBtn, editBtn, pinBtn, ocrBtn, moreBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 6
        btnRow.distribution = .fillEqually
        btnRow.translatesAutoresizingMaskIntoConstraints = false

        bg.addSubview(infoLabel)
        bg.addSubview(closeBtn)
        bg.addSubview(imgView)
        bg.addSubview(btnRow)

        NSLayoutConstraint.activate([
            bg.widthAnchor.constraint(equalToConstant: w),
            bg.heightAnchor.constraint(equalToConstant: h),

            infoLabel.topAnchor.constraint(equalTo: bg.topAnchor, constant: 12),
            infoLabel.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -8),

            closeBtn.centerYAnchor.constraint(equalTo: infoLabel.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            closeBtn.widthAnchor.constraint(equalToConstant: 20),
            closeBtn.heightAnchor.constraint(equalToConstant: 20),

            imgView.topAnchor.constraint(equalTo: infoLabel.bottomAnchor, constant: 10),
            imgView.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            imgView.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            imgView.bottomAnchor.constraint(equalTo: btnRow.topAnchor, constant: -12),

            btnRow.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            btnRow.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -12),
            btnRow.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -12),
            btnRow.heightAnchor.constraint(equalToConstant: 28)
        ])

        contentView = bg
        setFrame(rect, display: true)
        installTracking(on: bg)
    }

    private func makeActionButton(title: String, symbol: String, tip: String, action: Selector, prominent: Bool = false) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        btn.imagePosition = .imageLeading
        btn.toolTip = tip
        btn.bezelStyle = .rounded
        btn.controlSize = .regular
        if prominent {
            btn.keyEquivalent = "\r"
            btn.bezelColor = .controlAccentColor
        }
        return btn
    }

    private func installTracking(on view: NSView) {
        let area = NSTrackingArea(
            rect: view.bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        view.addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        dismissWorkItem?.cancel()
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        scheduleAutoDismiss()
    }

    override var canBecomeKey: Bool { true }

    func show() {
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        scheduleAutoDismiss()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                copyClicked()
                return true
            case "s":
                saveClicked()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 || event.charactersIgnoringModifiers?.lowercased() == "e" {
            editClicked()
            return
        }
        if event.keyCode == 53 {
            closeClicked()
            return
        }
        super.keyDown(with: event)
    }

    private func scheduleAutoDismiss() {
        dismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isMouseInside else { return }
            self.close()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 9.0, execute: work)
    }

    override func cancelOperation(_ sender: Any?) {
        closeClicked()
    }

    @objc private func editClicked() { dismissWorkItem?.cancel(); close(); onOpenEditor() }
    @objc private func copyClicked() { dismissWorkItem?.cancel(); close(); onCopy() }
    @objc private func saveClicked() { dismissWorkItem?.cancel(); close(); onSave() }
    @objc private func pinClicked() { dismissWorkItem?.cancel(); close(); onPin() }
    @objc private func ocrClicked() { dismissWorkItem?.cancel(); close(); onOCR() }
    @objc private func closeClicked() { dismissWorkItem?.cancel(); close() }

    @objc private func moreClicked(_ sender: NSButton) {
        dismissWorkItem?.cancel()
        let menu = NSMenu()
        menu.addItem(withTitle: "Save As…", action: #selector(actSaveAs), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Auto-Redact Secrets & Edit", action: #selector(actAutoRedact), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Discard", action: #selector(closeClicked), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func actSaveAs() { close(); onSaveAs() }
    @objc private func actAutoRedact() { close(); onAutoRedactEdit() }
}

private final class ClickablePreviewImageView: NSImageView, NSDraggingSource, NSFilePromiseProviderDelegate {
    var onClick: (() -> Void)?
    var sourceCGImage: CGImage?
    var sourceAppName: String = "Zapp"

    private var dragOrigin: NSPoint = .zero
    private var didStartDrag = false
    private let filePromiseQueue = OperationQueue()

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragOrigin = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let cg = sourceCGImage, let img = image else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - dragOrigin.x, pt.y - dragOrigin.y) >= 5 else { return }
        didStartDrag = true

        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: self)
        let item = NSDraggingItem(pasteboardWriter: provider)
        let previewRect = NSRect(x: pt.x - 48, y: pt.y - 34, width: 96, height: 68)
        item.setDraggingFrame(previewRect, contents: img)
        _ = cg
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if !didStartDrag {
            onClick?()
        }
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .generic
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        let w = sourceCGImage?.width ?? 0
        let h = sourceCGImage?.height ?? 0
        let base = ExportManager.generateConfiguredFilename(
            sourceAppName: sourceAppName,
            width: w,
            height: h,
            mediaType: "Screenshot",
            incrementCounter: true
        )
        return "\(base).png"
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let cg = self?.sourceCGImage else {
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

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        filePromiseQueue
    }
}
