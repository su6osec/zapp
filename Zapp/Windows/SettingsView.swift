import Cocoa
import SwiftUI
import UniformTypeIdentifiers

final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let hosting = NSHostingController(rootView: SettingsView())
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 590),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Zapp Settings"
        win.isReleasedWhenClosed = false
        win.hidesOnDeactivate = false
        win.minSize = NSSize(width: 620, height: 520)
        win.center()
        win.contentViewController = hosting
        super.init(window: win)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }

            shortcutsTab
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }

            captureTab
                .tabItem { Label("Capture", systemImage: "viewfinder") }

            exportTab
                .tabItem { Label("Export", systemImage: "square.and.arrow.down") }
        }
        .padding(16)
        .frame(minWidth: 620, idealWidth: 650, minHeight: 520, idealHeight: 590)
    }

    private func settingCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func describedToggle(_ title: String, isOn: Binding<Bool>, description: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: isOn)
            settingCaption(description)
        }
        .padding(.vertical, 2)
    }

    private func describedPicker<SelectionValue: Hashable, Content: View>(
        _ title: String,
        selection: Binding<SelectionValue>,
        description: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(title, selection: selection, content: content)
            settingCaption(description)
        }
        .padding(.vertical, 2)
    }

    private var generalTab: some View {
        Form {
            Section("Startup & Menu Bar") {
                describedToggle(
                    "Launch at Login",
                    isOn: $settings.launchAtLogin,
                    description: "Automatically start Zapp in the background when you sign in to macOS."
                )
                describedToggle(
                    "Show Menu Bar Icon",
                    isOn: $settings.showMenuBarIcon,
                    description: "Keep the Zapp icon visible in the top macOS menu bar for instant actions."
                )
                describedToggle(
                    "Show Dock Icon",
                    isOn: $settings.showDockIconWhenActive,
                    description: "Show Zapp in the Dock while an editor window is open."
                )
                describedPicker(
                    "Menu Bar Click",
                    selection: $settings.menuBarClickMode,
                    description: "Choose whether left-clicking the menu bar icon opens the menu or starts Area Capture."
                ) {
                    ForEach(MenuBarClickMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section("Editor & Notifications") {
                describedToggle(
                    "Preview Thumbnail",
                    isOn: $settings.showPreviewThumbnail,
                    description: "Show a quick draggable preview HUD after capturing before opening the full editor."
                )
                describedPicker(
                    "Esc Key Action",
                    selection: $settings.escBehavior,
                    description: "Choose what happens automatically when you press Esc inside the editor."
                ) {
                    ForEach(EscBehavior.allCases) { b in
                        Text(b.title).tag(b)
                    }
                }
                describedPicker(
                    "Quit Action (⌘Q)",
                    selection: $settings.quitChoice,
                    description: "Control whether pressing ⌘Q asks, closes only the front window, or quits Zapp completely."
                ) {
                    ForEach(QuitConfirmationChoice.allCases) { c in
                        Text(c.title).tag(c)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Toast Duration")
                        Spacer()
                        Slider(value: $settings.toastDuration, in: 0.8...5.0, step: 0.2)
                            .frame(width: 180)
                        Text(String(format: "%.1fs", settings.toastDuration))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    settingCaption("How long floating confirmation banners stay on screen.")
                }
                .padding(.vertical, 2)
                describedToggle(
                    "System Notifications",
                    isOn: $settings.useNativeNotificationFallback,
                    description: "Deliver capture and clipboard banners through macOS Notification Center instead of Zapp's HUD."
                )
            }

            Section("About & Updates") {
                describedToggle(
                    "Automatically check GitHub for updates",
                    isOn: $settings.autoCheckUpdates,
                    description: "Check su6osec/zapp on GitHub automatically and notify when a new release is available."
                )
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Software Updates & Version")
                        settingCaption("View current version, check GitHub for releases, and install updates without losing saved data.")
                    }
                    Spacer()
                    Button("About Zapp…") {
                        AboutUpdateWindowController.shared.show()
                    }
                    .fixedSize()
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
    }

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Click any shortcut field and press your desired key combination. Press ⌫ to clear or Esc to cancel.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(HotkeyAction.allCases) { action in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.title)
                            Text(shortcutDescription(for: action))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        HotkeyRecorderField(binding: Binding(
                            get: { settings.binding(for: action) },
                            set: { settings.setBinding($0, for: action) }
                        ))
                        .frame(width: 150)
                    }
                    .padding(.vertical, 2)
                }
            }
            .cornerRadius(8)

            HStack {
                Button("macOS Shortcuts…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button("Reset Defaults") {
                    for action in HotkeyAction.allCases {
                        settings.setBinding(action.defaultBinding, for: action)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func shortcutDescription(for action: HotkeyAction) -> String {
        switch action {
        case .areaCapture: return "Freeze screen and drag to capture a custom region."
        case .fullscreenCapture: return "Capture the entire active display immediately."
        case .windowCapture: return "Hover and click any app window cleanly."
        case .scrollingCapture: return "Auto-scroll and stitch long pages into one tall image."
        case .instantOCR: return "Recognize text or QR codes directly to your clipboard."
        case .loadClipboard: return "Open the current clipboard image inside Zapp Editor."
        case .quickRecord: return "Start or stop screen recording for a selected region."
        case .repeatArea: return "Re-capture the exact region from your last area drag."
        case .colorEyedropper: return "Sample any pixel color (HEX / RGB / OKLCH) to clipboard."
        case .captureLibrary: return "Browse screenshots with Apple Vision OCR search."
        case .clipboardHistory: return "Open CopyClip-style clipboard manager for text, images & docs."
        }
    }

    private var captureTab: some View {
        Form {
            Section("Screenshot Borders & Shadow") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Rounded Corners")
                        Spacer()
                        Slider(value: Binding(
                            get: { Double(settings.screenshotCornerRadius) },
                            set: { settings.screenshotCornerRadius = CGFloat($0) }
                        ), in: 0...64, step: 2)
                        .frame(width: 180)
                        Text(settings.screenshotCornerRadius <= 0 ? "Off" : "\(Int(settings.screenshotCornerRadius)) px")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    settingCaption("Round corners equally on all four sides with transparent edges (0 turns rounding off).")
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Drop Shadow")
                        Spacer()
                        Slider(value: Binding(
                            get: { Double(settings.screenshotShadowRadius) },
                            set: { settings.screenshotShadowRadius = CGFloat($0) }
                        ), in: 0...60, step: 2)
                        .frame(width: 180)
                        Text(settings.screenshotShadowRadius <= 0 ? "Off" : "\(Int(settings.screenshotShadowRadius)) px")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    settingCaption("Soft ambient shadow rendered cleanly behind rounded screenshots.")
                }
                .padding(.vertical, 2)
            }

            Section("Window Capture") {
                describedPicker(
                    "Window Backdrop",
                    selection: $settings.windowCaptureMode,
                    description: "Choose shadow, borderless, solid color, or desktop wallpaper framing around captured windows."
                ) {
                    ForEach(WindowCaptureBackdropMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if settings.windowCaptureMode == .solidColor {
                    VStack(alignment: .leading, spacing: 3) {
                        TextField("Backdrop Hex", text: $settings.windowSolidColorHex)
                        settingCaption("Hex color behind solid-backdrop window captures (for example #1E293B).")
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("Selection") {
                describedToggle(
                    "Show Floating Action Bar After Area Drag",
                    isOn: $settings.showSelectionActionBar,
                    description: "Display quick Edit, Copy (⌘C), Save (⌘S), Pin, OCR, Scroll, and Record buttons below your selection."
                )
            }

            Section("Scrolling & Recording") {
                describedToggle(
                    "Reverse Scroll",
                    isOn: $settings.reverseScrollDirection,
                    description: "Flip synthetic wheel direction if Scrolling Capture moves upward instead of downward."
                )
                describedPicker(
                    "Record Format",
                    selection: $settings.recordingFormat,
                    description: "Record high-framerate 60fps MP4 video (with audio) or lightweight animated GIF."
                ) {
                    Text("MP4 (60fps)").tag("mp4")
                    Text("Animated GIF").tag("gif")
                }
                describedPicker(
                    "Video Quality",
                    selection: $settings.recordQuality,
                    description: "Resolution and bitrate preset used for MP4 screen recordings."
                ) {
                    Text("Auto").tag("auto")
                    Text("1080p").tag("1080")
                    Text("4K").tag("4k")
                    Text("Best (Native)").tag("best")
                }
                describedToggle(
                    "Highlight Mouse Clicks",
                    isOn: $settings.recordClickHighlight,
                    description: "Draw subtle ripple rings on clicks during screen recordings."
                )
                describedToggle(
                    "Show Keystroke Pill",
                    isOn: $settings.recordKeystrokeHUD,
                    description: "Display keyboard shortcuts pressed during recordings on screen."
                )
                describedToggle(
                    "3-2-1 Countdown Before Recording",
                    isOn: $settings.recordCountdownEnabled,
                    description: "Show a 3-second countdown (Esc to cancel) before capture begins."
                )
                describedToggle(
                    "Record System Audio",
                    isOn: $settings.recordSystemAudio,
                    description: "Include desktop and application audio output in MP4 recordings."
                )
                describedToggle(
                    "Record Microphone",
                    isOn: $settings.recordMicrophone,
                    description: "Mix microphone voice cleanly with system audio into one compatible MP4 track."
                )
                describedToggle(
                    "Open Video Trimmer After MP4",
                    isOn: $settings.showVideoTrimmerAfterRecord,
                    description: "Launch trim, speed, frame-grab, and GIF export studio as soon as recording stops."
                )
            }

            Section("Clipboard Clips") {
                describedToggle(
                    "Auto-Paste on Clip Click (⌘V)",
                    isOn: $settings.clipboardAutoPaste,
                    description: "Clicking a clip (or pressing ↩ / ⌘1–9) switches back to your previous app and pastes it via Accessibility."
                )
                describedToggle(
                    "Ignore Concealed / Password Manager Clips",
                    isOn: $settings.clipboardIgnoreConcealed,
                    description: "Skip saving passwords marked concealed by Apple Passwords, 1Password, Bitwarden, or private pasteboards."
                )
                if !settings.clipboardIgnoreConcealed {
                    describedToggle(
                        "Mask Sensitive Clips as ••••••••",
                        isOn: $settings.clipboardMaskConcealed,
                        description: "Hide password-manager text previews in the clips list while still allowing paste."
                    )
                }
                describedPicker(
                    "Max Saved Clips",
                    selection: $settings.clipboardMaxCount,
                    description: "Limit unpinned clipboard items stored on disk; pinned clips are never pruned automatically."
                ) {
                    Text("Unlimited").tag(0)
                    Text("50 Clips").tag(50)
                    Text("200 Clips").tag(200)
                    Text("500 Clips").tag(500)
                }
            }

            Section("Face Cam Recording Bubble") {
                describedToggle(
                    "Show Shaped Face Cam During Recording",
                    isOn: $settings.recordWebcamBubble,
                    description: "Overlay a live camera bubble on recordings and automatically power off camera/mic when finished."
                )
                describedPicker(
                    "Face Shape",
                    selection: $settings.webcamShape,
                    description: "Pick the silhouette mask used for your floating camera overlay."
                ) {
                    ForEach(WebcamShape.allCases) { shape in
                        Label(shape.title, systemImage: shape.symbolName).tag(shape)
                    }
                }
                describedPicker(
                    "Frame Style",
                    selection: $settings.webcamBorderStyle,
                    description: "Choose a borderless edge, frosted ring, or gradient glow around your Face Cam."
                ) {
                    ForEach(WebcamBorderStyle.allCases) { border in
                        Text(border.title).tag(border)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Bubble Size", selection: Binding(
                        get: { settings.webcamBubbleSize },
                        set: { settings.webcamCustomExtent = 0; settings.webcamBubbleSize = $0 }
                    )) {
                        ForEach(WebcamBubbleSize.allCases) { sz in
                            Text(sz.title).tag(sz)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    settingCaption("Default diameter for the camera overlay (you can also resize via scroll wheel while hovering).")
                }
                .padding(.vertical, 2)
                describedToggle(
                    "Mirror Camera Horizontally",
                    isOn: $settings.webcamMirrorVideo,
                    description: "Flip your camera horizontally like a natural mirror."
                )
                let cameras = WebcamBubbleController.availableVideoDevices()
                if cameras.count > 1 {
                    describedPicker(
                        "Camera Input",
                        selection: $settings.webcamDeviceID,
                        description: "Select which camera is used for the Face Cam bubble."
                    ) {
                        Text("System Default").tag("")
                        ForEach(cameras, id: \.uniqueID) { cam in
                            Text(cam.localizedName).tag(cam.uniqueID)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Button("Preview Face Cam") {
                            WebcamBubbleController.shared.show()
                        }
                        Button("Hide Preview") {
                            WebcamBubbleController.shared.hide()
                        }
                    }
                    settingCaption("Test your camera shape, lighting, and screen placement before recording.")
                }
                .padding(.vertical, 2)
            }

            Section("OCR (Apple Vision)") {
                describedToggle(
                    "Remove Line Breaks",
                    isOn: $settings.ocrRemoveLineBreaks,
                    description: "Join multi-line OCR text into clean single paragraphs when copying."
                )
                describedToggle(
                    "Clean Double Spaces",
                    isOn: $settings.ocrCleanDoubleSpaces,
                    description: "Collapse repeated spaces from optical text recognition automatically."
                )
                describedPicker(
                    "OCR Language",
                    selection: Binding(
                        get: { settings.ocrLanguages.first ?? "en-US" },
                        set: { settings.ocrLanguages = [$0] }
                    ),
                    description: "Primary language model used by on-device Apple Vision OCR."
                ) {
                    ForEach(VisionEngine.availableLanguages, id: \.code) { lang in
                        Text(lang.name).tag(lang.code)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var exportTab: some View {
        Form {
            Section("Saving & Format") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Save Folder")
                        Spacer()
                        Text(settings.saveFolderDisplayPath)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 230, alignment: .trailing)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            if panel.runModal() == .OK, let url = panel.url {
                                try? settings.setSaveFolderURL(url)
                            }
                        }
                    }
                    settingCaption("Destination folder for ⌘S saves and screen recordings (default: Desktop).")
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    TextField("Filename Template", text: $settings.filenameTemplate)
                    settingCaption("Pattern for exported filenames. Supported tokens: {date}, {time}, {app}, {w}x{h}.")
                }
                .padding(.vertical, 2)

                describedPicker(
                    "Image Format",
                    selection: $settings.exportFormat,
                    description: "Smart Auto picks lossless PNG for sharp UI/text and compact JPEG for photographic images."
                ) {
                    ForEach(ExportFormatMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                describedToggle(
                    "Downscale 1x (144 DPI)",
                    isOn: $settings.downscaleTo1x,
                    description: "Resize Retina 2x screenshots to standard 1x dimensions to shrink file sizes for docs & web."
                )
                describedToggle(
                    "Keep Save As Case",
                    isOn: $settings.preserveSaveAsCase,
                    description: "Preserve custom uppercase or lowercase file extensions (such as .PNG or .jpg) in Save As."
                )
            }
        }
        .formStyle(.grouped)
    }
}
