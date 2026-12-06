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
                    "Show Pressed Keyboard Buttons",
                    isOn: $settings.recordKeystrokeHUD,
                    description: "Display large, readable keycap buttons on screen when pressing keys during recordings."
                )
                describedPicker(
                    "Keystroke Button Size",
                    selection: $settings.recordKeystrokeSize,
                    description: "Choose how large pressed keyboard buttons appear on screen and in recordings."
                ) {
                    ForEach(KeystrokeHUDSize.allCases) { sz in
                        Text(sz.title).tag(sz)
                    }
                }
                describedToggle(
                    "Keystroke Sound Effect",
                    isOn: $settings.recordKeystrokeSound,
                    description: "Play a tactile sound effect on key presses while recording (included in MP4 when System Audio is on)."
                )
                .onChange(of: settings.recordKeystrokeSound) { _, enabled in
                    if enabled {
                        KeystrokeSoundPlayer.shared.play(style: settings.recordKeystrokeSoundStyle)
                    }
                }
                if settings.recordKeystrokeSound {
                    HStack(spacing: 8) {
                        describedPicker(
                            "Sound Style",
                            selection: $settings.recordKeystrokeSoundStyle,
                            description: "Switch between crisp tactile clicks or mute Keystroke Sound Effect above for silent mode."
                        ) {
                            ForEach(KeystrokeSoundStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                        .onChange(of: settings.recordKeystrokeSoundStyle) { _, newStyle in
                            KeystrokeSoundPlayer.shared.play(style: newStyle)
                        }

                        Button {
                            KeystrokeSoundPlayer.shared.play(style: settings.recordKeystrokeSoundStyle)
                        } label: {
                            Image(systemName: "speaker.wave.2")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Preview selected keystroke sound")
                    }
                }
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

                FilenameBuilderView(settings: settings)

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

// MARK: - Smart Visual Filename Builder (Prefix + Preset Dropdown + Draggable Custom Tags + Live Preview)

private struct FilenameBuilderView: View {
    @ObservedObject var settings: AppSettings
    @State private var lastNonCustomPreset: FilenamePreset = .nameDateTime
    @State private var draggingTagIndex: Int?

    private var livePreviews: (screenshot: String, video: String) {
        _ = settings.filenamePrefix
        _ = settings.filenamePreset
        _ = settings.filenameCustomTags
        _ = settings.filenameSeparator
        _ = settings.filenameNextNumber
        _ = settings.exportFormat
        _ = settings.downscaleTo1x
        _ = settings.recordingFormat
        return ExportManager.previewFilenames()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top Controls: Editable Name + Preset Dropdown + Custom Button
            HStack(spacing: 8) {
                Text("Filename")
                    .font(.body)

                Spacer(minLength: 8)

                TextField("", text: $settings.filenamePrefix, prompt: Text("Zapp"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 112)
                    .help("Base name placed before tags (editable to any name)")

                Text("+")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.secondary)

                Picker("", selection: $settings.filenamePreset) {
                    ForEach(FilenamePreset.allCases) { preset in
                        Text(preset == .custom ? "Custom Tags" : preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
                .onChange(of: settings.filenamePreset) { oldVal, newVal in
                    if newVal != .custom {
                        lastNonCustomPreset = newVal
                    } else if oldVal != .custom && settings.filenameCustomTags.isEmpty {
                        settings.filenameCustomTags = oldVal.defaultTags
                    }
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if settings.filenamePreset == .custom {
                            settings.filenamePreset = lastNonCustomPreset
                        } else {
                            let currentPreset = settings.filenamePreset
                            lastNonCustomPreset = currentPreset
                            let matchesAnyPreset = FilenamePreset.allCases.contains {
                                $0 != .custom && $0.defaultTags == settings.filenameCustomTags
                            }
                            if settings.filenameCustomTags.isEmpty || matchesAnyPreset {
                                settings.filenameCustomTags = currentPreset.defaultTags
                            }
                            settings.filenamePreset = .custom
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Custom")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(settings.filenamePreset == .custom ? Color.accentColor : Color.primary.opacity(0.08))
                    )
                    .foregroundColor(settings.filenamePreset == .custom ? .white : .primary)
                }
                .buttonStyle(.plain)
                .help("Customize and drag naming tags cleanly")
            }

            Text("Edit the base name (default Zapp) and pick a pattern or click Custom to drag tags.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Custom Draggable Tag Builder (when Custom is active)
            if settings.filenamePreset == .custom {
                VStack(alignment: .leading, spacing: 9) {
                    // Separator & Counter row
                    HStack(spacing: 10) {
                        Text("Separator:")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Picker("", selection: $settings.filenameSeparator) {
                            ForEach(FilenameSeparator.allCases) { sep in
                                Text(sep.label).tag(sep)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()

                        Spacer()

                        if settings.filenameCustomTags.contains(.number) {
                            Button("Reset #\(String(format: "%03d", settings.filenameNextNumber)) → #001") {
                                settings.filenameNextNumber = 1
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    // Active Naming Track (Editable Base Name -> Draggable Tag Sequence)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Active Pattern (drag tags to reorder or drop new tags below):")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)

                        WrappingTagLayout(spacing: 6, lineSpacing: 6) {
                            let prefixTrimmed = settings.filenamePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !prefixTrimmed.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "textformat")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(prefixTrimmed)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.18))
                                .foregroundColor(.accentColor)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(Color.accentColor.opacity(0.45), lineWidth: 1)
                                )
                                .cornerRadius(7)
                                .help("Editable Base Name (change in text field above)")
                            }

                            ForEach(Array(settings.filenameCustomTags.enumerated()), id: \.offset) { idx, tag in
                                activeTagPill(tag, index: idx)
                                    .onDrag {
                                        draggingTagIndex = idx
                                        return NSItemProvider(object: "move:\(idx)" as NSString)
                                    }
                                    .onDrop(
                                        of: [UTType.text],
                                        delegate: FilenameTagDropDelegate(
                                            targetIndex: idx,
                                            tags: $settings.filenameCustomTags,
                                            draggingIndex: $draggingTagIndex
                                        )
                                    )
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                        )
                        .cornerRadius(8)
                        .onDrop(
                            of: [UTType.text],
                            delegate: FilenameContainerAppendDelegate(
                                tags: $settings.filenameCustomTags,
                                draggingIndex: $draggingTagIndex
                            )
                        )
                    }

                    // Available Tags Palette (Drag or Click to Append)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Available Tags (drag onto pattern above or click to add):")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)

                        WrappingTagLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(FilenameTag.allCases) { tag in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        settings.filenameCustomTags.append(tag)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: tag.symbolName)
                                            .font(.system(size: 10))
                                        Text(tag.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        Image(systemName: "plus.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(.accentColor)
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.06))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                                    )
                                    .cornerRadius(7)
                                }
                                .buttonStyle(.plain)
                                .onDrag {
                                    draggingTagIndex = nil
                                    return NSItemProvider(object: "add:\(tag.rawValue)" as NSString)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.035))
                .cornerRadius(9)
            }

            // Live Screenshot & Video Saved Output Preview
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "photo")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .frame(width: 14)
                    Text("Screenshot:")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text(livePreviews.screenshot)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 7) {
                    Image(systemName: "film")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.red)
                        .frame(width: 14)
                    Text("Recording:")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text(livePreviews.video)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
            )
            .cornerRadius(8)
        }
        .padding(.vertical, 4)
    }

    private func activeTagPill(_ tag: FilenameTag, index: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.secondary)
            Image(systemName: tag.symbolName)
                .font(.system(size: 10.5))
                .foregroundColor(.accentColor)
            Text(tag.title)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    if settings.filenameCustomTags.count > 1 || !settings.filenamePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        settings.filenameCustomTags.remove(at: index)
                    }
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove tag")
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.primary.opacity(0.16), lineWidth: 0.85)
        )
        .cornerRadius(7)
    }
}

private struct FilenameTagDropDelegate: DropDelegate {
    let targetIndex: Int
    @Binding var tags: [FilenameTag]
    @Binding var draggingIndex: Int?

    func dropEntered(info: DropInfo) {
        guard let from = draggingIndex,
              from != targetIndex,
              from >= 0, from < tags.count,
              targetIndex >= 0, targetIndex < tags.count else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            let item = tags.remove(at: from)
            tags.insert(item, at: targetIndex)
            draggingIndex = targetIndex
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: draggingIndex != nil ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if draggingIndex != nil {
            draggingIndex = nil
            return true
        }
        guard let provider = info.itemProviders(for: [UTType.text]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let str = item as? String, str.hasPrefix("add:") else { return }
            let raw = String(str.dropFirst(4))
            if let tag = FilenameTag(rawValue: raw) {
                DispatchQueue.main.async {
                    let insertAt = max(0, min(tags.count, targetIndex))
                    tags.insert(tag, at: insertAt)
                }
            }
        }
        return true
    }
}

private struct FilenameContainerAppendDelegate: DropDelegate {
    @Binding var tags: [FilenameTag]
    @Binding var draggingIndex: Int?

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: draggingIndex != nil ? .move : .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if draggingIndex != nil {
            draggingIndex = nil
            return true
        }
        guard let provider = info.itemProviders(for: [UTType.text]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let str = item as? String, str.hasPrefix("add:") else { return }
            let raw = String(str.dropFirst(4))
            if let tag = FilenameTag(rawValue: raw) {
                DispatchQueue.main.async {
                    tags.append(tag)
                }
            }
        }
        return true
    }
}

/// Horizontal tag-wrapping layout so each tag pill keeps its natural intrinsic width cleanly.
private struct WrappingTagLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var curX: CGFloat = 0
        var curY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if curX > 0 && curX + size.width > maxWidth {
                curX = 0
                curY += lineHeight + lineSpacing
                lineHeight = 0
            }
            usedWidth = max(usedWidth, curX + size.width)
            curX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(
            width: maxWidth.isFinite ? maxWidth : usedWidth,
            height: curY + lineHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var curX = bounds.minX
        var curY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if curX > bounds.minX && curX + size.width > bounds.maxX {
                curX = bounds.minX
                curY += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: curX, y: curY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            curX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
