import Cocoa
import SwiftUI

/// Floating "what would you like to record?" pill shown when Quick Record (⌘⇧R) is pressed.
///
/// It lets the user pick Full Screen / Window / Area before anything starts, and offers the
/// recording toggles (mic, system audio, countdown, quality) in one place so the common case
/// never requires opening Settings first.
final class RecordingSourcePill {
    static let shared = RecordingSourcePill()

    enum Source {
        case fullScreen
        case window
        case area
    }

    private var panel: PillPanel?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var globalMouseMonitor: Any?

    /// Shows the pill. Toggling the shortcut again while it is visible dismisses it.
    func show(onSelect: @escaping (Source) -> Void) {
        if panel != nil {
            dismiss()
            return
        }

        let model = PillModel()
        let root = RecordingSourcePillView(model: model) { [weak self] source in
            self?.dismiss()
            onSelect(source)
        }

        let hosting = NSHostingView(rootView: root)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let panel = PillPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.onEscape = { [weak self] in self?.dismiss() }

        let vc = NSViewController()
        vc.view = hosting
        panel.contentViewController = vc
        panel.setContentSize(hosting.fittingSize)

        let screen = Self.screenForMouse() ?? NSScreen.main ?? NSScreen.screens.first
        if let screen {
            let size = panel.frame.size
            let origin = NSPoint(
                x: screen.frame.midX - size.width / 2,
                y: screen.frame.maxY - size.height - 72
            )
            panel.setFrameOrigin(origin)
        }

        self.panel = panel
        installMonitors(for: panel)
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func dismiss() {
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        panel?.orderOut(nil)
        panel = nil
    }

    private func installMonitors(for panel: NSPanel) {
        // Esc dismisses whether or not Zapp is the frontmost application.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.dismiss()
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.dismiss() }
        }
        // Clicking anywhere outside the pill dismisses it.
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            let loc = NSEvent.mouseLocation
            if !panel.frame.contains(loc) { self.dismiss() }
        }
    }

    private static func screenForMouse() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) } ?? NSScreen.main
    }
}

/// Borderless panel that can become key (so Esc is delivered) without activating Zapp.
private final class PillPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Shared, instantly-persisted toggles for the pill.
final class PillModel: ObservableObject {
    @Published var mic: Bool {
        didSet { AppSettings.shared.recordMicrophone = mic }
    }
    @Published var audio: Bool {
        didSet { AppSettings.shared.recordSystemAudio = audio }
    }
    @Published var webcam: Bool {
        didSet { AppSettings.shared.recordWebcamBubble = webcam }
    }
    @Published var clicks: Bool {
        didSet { AppSettings.shared.recordClickHighlight = clicks }
    }
    @Published var keys: Bool {
        didSet { AppSettings.shared.recordKeystrokeHUD = keys }
    }
    @Published var keySound: Bool {
        didSet { AppSettings.shared.recordKeystrokeSound = keySound }
    }
    @Published var countdown: Bool {
        didSet { AppSettings.shared.recordCountdownEnabled = countdown }
    }
    @Published var format: String {
        didSet { AppSettings.shared.recordingFormat = format }
    }
    @Published var quality: String {
        didSet { AppSettings.shared.recordQuality = quality }
    }

    init() {
        mic = AppSettings.shared.recordMicrophone
        audio = AppSettings.shared.recordSystemAudio
        webcam = AppSettings.shared.recordWebcamBubble
        clicks = AppSettings.shared.recordClickHighlight
        keys = AppSettings.shared.recordKeystrokeHUD
        keySound = AppSettings.shared.recordKeystrokeSound
        countdown = AppSettings.shared.recordCountdownEnabled
        format = AppSettings.shared.recordingFormat
        quality = AppSettings.shared.recordQuality
    }
}

struct RecordingSourcePillView: View {
    @ObservedObject var model: PillModel
    let onSelect: (RecordingSourcePill.Source) -> Void

    private let qualities: [(value: String, label: String)] = [
        ("auto", "Auto"),
        ("1080", "1080p"),
        ("4k", "4K"),
        ("best", "Best")
    ]

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.red)
                Text("What would you like to record?")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                Spacer()
                Text("ESC")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
            }
            .padding(.horizontal, 2)

            HStack(spacing: 8) {
                sourceButton(.fullScreen, "rectangle.dashed", "Full Screen")
                sourceButton(.window, "macwindow", "Window")
                sourceButton(.area, "scope", "Area")
            }

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    toggleChip(symbol: model.mic ? "mic.fill" : "mic.slash",
                               label: "Mic",
                               isOn: model.mic) { model.mic.toggle() }
                    toggleChip(symbol: "speaker.wave.2.fill",
                               label: "Audio",
                               isOn: model.audio) { model.audio.toggle() }
                    toggleChip(symbol: model.webcam ? "video.fill" : "video",
                               label: "Cam",
                               isOn: model.webcam) { model.webcam.toggle() }
                    toggleChip(symbol: "timer",
                               label: "Timer",
                               isOn: model.countdown) { model.countdown.toggle() }
                }

                HStack(spacing: 4) {
                    toggleChip(symbol: "cursorarrow.click.2",
                               label: "Clicks",
                               isOn: model.clicks) { model.clicks.toggle() }
                    toggleChip(symbol: "keyboard",
                               label: "Keys",
                               isOn: model.keys) { model.keys.toggle() }
                    toggleChip(symbol: model.keySound ? "speaker.wave.1.fill" : "speaker.slash",
                               label: "Sound",
                               isOn: model.keySound) {
                        model.keySound.toggle()
                        if model.keySound {
                            KeystrokeSoundPlayer.shared.play(style: AppSettings.shared.recordKeystrokeSoundStyle)
                        }
                    }
                    .opacity(model.keys ? 1.0 : 0.62)
                    .help(model.keySound ? "Keystroke sound effect ON — click to mute" : "Keystroke sound effect OFF — click to enable")

                    Button {
                        model.format = (model.format == "gif") ? "mp4" : "gif"
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: model.format == "gif" ? "photo.on.rectangle" : "film")
                            Text(model.format == "gif" ? "GIF" : "MP4")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(chipFill(isOn: model.format == "gif")))
                        .overlay(Capsule().strokeBorder(model.format == "gif" ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Switch between high-color 60fps MP4 and animated GIF")

                    Menu {
                        ForEach(qualities, id: \.value) { q in
                            Button {
                                model.quality = q.value
                            } label: {
                                if model.quality == q.value {
                                    Label(q.label, systemImage: "checkmark")
                                } else {
                                    Text(q.label)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gauge.with.needle")
                            Text(qualityLabel)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(chipFill(isOn: false)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .padding(1)
    }

    private var qualityLabel: String {
        qualities.first { $0.value == model.quality }?.label ?? "Best"
    }

    private func sourceButton(_ source: RecordingSourcePill.Source, _ symbol: String, _ title: String) -> some View {
        Button {
            onSelect(source)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .frame(height: 22)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .frame(width: 102, height: 60)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleChip(symbol: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(isOn ? .primary : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .fixedSize()
            .background(Capsule().fill(chipFill(isOn: isOn)))
            .overlay(
                Capsule().strokeBorder(isOn ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isOn ? "On — click to turn off" : "Off — click to turn on")
    }

    private func chipFill(isOn: Bool) -> Color {
        isOn ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06)
    }
}
