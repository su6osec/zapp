import Cocoa
import SwiftUI
import Combine
import ApplicationServices
import ScreenCaptureKit
import AVFoundation

@MainActor
private final class OnboardingNavigationState: ObservableObject {
    @Published var step: Int = 0
}

final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let shared = OnboardingWindowController()
    private let navState = OnboardingNavigationState()

    private init() {
        let nav = navState
        let hosting = NSHostingController(rootView: OnboardingWizardView(navState: nav) {
            UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
            OnboardingWindowController.shared.close()
        })
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 590),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Welcome to Zapp"
        win.isReleasedWhenClosed = false
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.hidesOnDeactivate = false
        win.minSize = NSSize(width: 640, height: 588)
        win.contentViewController = hosting
        super.init(window: win)
        win.delegate = self
        centerOnScreen()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
        return true
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }

    func show(initialStep: Int? = nil) {
        if let initialStep {
            navState.step = min(max(initialStep, 0), 3)
        }
        // Temporarily run as a regular foreground app while Setup Guide is open so system
        // permission popups return focus to Zapp instead of un-minimizing background apps.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        showWindow(nil)
        centerOnScreen()
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, let win = self.window, win.isVisible else { return }
            self.centerOnScreen()
            win.orderFrontRegardless()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func centerOnScreen() {
        guard let window else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let origin = NSPoint(
            x: round(vf.midX - size.width / 2),
            y: round(vf.midY - size.height / 2)
        )
        window.setFrameOrigin(origin)
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

@MainActor
private final class PermissionsMonitor: ObservableObject {
    @Published var hasScreenRecording: Bool = CGPreflightScreenCaptureAccess()
    @Published var hasAccessibility: Bool = AXIsProcessTrusted() || CGPreflightPostEventAccess()
    @Published var hasCamera: Bool = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    @Published var hasMicrophone: Bool = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Published var screenRecordingNeedsSettings: Bool = false
    @Published var accessibilityNeedsSettings: Bool = false
    @Published var cameraNeedsSettings: Bool = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video))
    @Published var microphoneNeedsSettings: Bool = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
    @Published var resetStatusMessage: String? = nil

    var allGranted: Bool {
        hasScreenRecording && hasAccessibility && hasCamera && hasMicrophone
    }

    private static let resetStampKey = "lastTCCResetBinaryStamp"

    private static func currentBinaryStamp() -> String {
        let ver = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        if let execURL = Bundle.main.executableURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: execURL.path) {
            let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
            return "\(ver)-\(Int(mod))-\(size)"
        }
        return ver
    }

    /// Clears stale macOS TCC entries for *ungranted* services once per installed binary build
    /// using Apple's documented `/usr/bin/tccutil`, preventing stuck ON toggles from older builds.
    func resetStalePermissionsForNewBinaryIfNeeded() {
        let stamp = Self.currentBinaryStamp()
        let prev = UserDefaults.standard.string(forKey: Self.resetStampKey)
        guard prev != stamp else { return }
        UserDefaults.standard.set(stamp, forKey: Self.resetStampKey)

        refresh()
        guard !hasScreenRecording || !hasAccessibility else { return }
        resetUngrantedPermissionsViaTCCUtil(announceResult: false)
    }

    func resetStalePermissionsManually() {
        refresh()
        resetUngrantedPermissionsViaTCCUtil(announceResult: true)
    }

    private func resetUngrantedPermissionsViaTCCUtil(announceResult: Bool) {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }
        let resetAll = !hasScreenRecording && !hasAccessibility && !hasCamera && !hasMicrophone
        let services: [String]
        if resetAll {
            services = ["All"]
        } else {
            var list: [String] = []
            if !hasScreenRecording { list.append("ScreenCapture") }
            if !hasAccessibility {
                list.append("Accessibility")
                list.append("PostEvent")
            }
            if !hasCamera && cameraNeedsSettings { list.append("Camera") }
            if !hasMicrophone && microphoneNeedsSettings { list.append("Microphone") }
            services = list
        }
        guard !services.isEmpty else { return }

        if !hasScreenRecording {
            screenRecordingPrompted = false
            screenRecordingNeedsSettings = false
        }
        if !hasAccessibility {
            accessibilityPrompted = false
            accessibilityNeedsSettings = false
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            var anySuccess = false
            for svc in services {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                proc.arguments = ["reset", svc, bundleID]
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        anySuccess = true
                    }
                } catch {
                    // Continue attempting remaining services cleanly
                }
            }
            let succeeded = anySuccess
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.refresh()
                if announceResult {
                    self.resetStatusMessage = succeeded
                        ? "Cleared stale toggles. Click Grant to allow Zapp cleanly."
                        : "Could not clear all system toggles automatically — remove old Zapp entries with (–) in Settings."
                }
            }
        }
    }

    private var timer: Timer?
    private var activeObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var didResignActiveSincePrompt: Bool = false
    private var screenRecordingPrompted: Bool = false
    private var accessibilityPrompted: Bool = false

    func startPolling() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refresh()
                    if self.screenRecordingPrompted && !self.hasScreenRecording {
                        self.screenRecordingNeedsSettings = true
                    }
                    if self.accessibilityPrompted && !self.hasAccessibility {
                        self.accessibilityNeedsSettings = true
                    }
                }
            }
        }
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.didResignActiveSincePrompt = true
                }
            }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }

    func refresh() {
        let cgAccess = CGPreflightScreenCaptureAccess()
        let axAccess = AXIsProcessTrusted() || CGPreflightPostEventAccess()
        let camStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        hasScreenRecording = cgAccess
        hasAccessibility = axAccess
        hasCamera = (camStatus == .authorized)
        hasMicrophone = (micStatus == .authorized)
        if cgAccess {
            screenRecordingNeedsSettings = false
        }
        if axAccess {
            accessibilityNeedsSettings = false
        }
        cameraNeedsSettings = (camStatus == .denied || camStatus == .restricted)
        microphoneNeedsSettings = (micStatus == .denied || micStatus == .restricted)
    }

    func requestScreenRecording() {
        if CGPreflightScreenCaptureAccess() {
            hasScreenRecording = true
            screenRecordingNeedsSettings = false
            return
        }

        if screenRecordingNeedsSettings {
            openPrivacySettings(pane: "Privacy_ScreenCapture")
            return
        }

        didResignActiveSincePrompt = false
        screenRecordingPrompted = true

        // Trigger the macOS Screen Recording prompt first without opening System Settings directly.
        if CGRequestScreenCaptureAccess() {
            hasScreenRecording = true
            screenRecordingNeedsSettings = false
            return
        }

        // Fallback to ScreenCaptureKit prompt if CoreGraphics silently suppressed its dialog.
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !self.didResignActiveSincePrompt && !CGPreflightScreenCaptureAccess() {
                if (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) != nil {
                    self.hasScreenRecording = true
                    self.screenRecordingNeedsSettings = false
                    return
                }
            }

            try? await Task.sleep(nanoseconds: 650_000_000)
            self.refresh()
            if !self.hasScreenRecording && !self.didResignActiveSincePrompt {
                self.screenRecordingNeedsSettings = true
            }
        }
    }

    func requestAccessibility() {
        if AXIsProcessTrusted() || CGPreflightPostEventAccess() {
            hasAccessibility = true
            accessibilityNeedsSettings = false
            return
        }

        if accessibilityNeedsSettings {
            openPrivacySettings(pane: "Privacy_Accessibility")
            return
        }

        didResignActiveSincePrompt = false
        accessibilityPrompted = true
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        _ = CGRequestPostEventAccess()

        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 850_000_000)
            self.refresh()
            if !self.hasAccessibility && !self.didResignActiveSincePrompt {
                self.accessibilityNeedsSettings = true
            }
        }
    }

    func requestCamera() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .authorized {
            hasCamera = true
            cameraNeedsSettings = false
            return
        }
        if status == .denied || status == .restricted || cameraNeedsSettings {
            openPrivacySettings(pane: "Privacy_Camera")
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func requestMicrophone() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized {
            hasMicrophone = true
            microphoneNeedsSettings = false
            return
        }
        if status == .denied || status == .restricted || microphoneNeedsSettings {
            openPrivacySettings(pane: "Privacy_Microphone")
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    func openPrivacySettings(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct OnboardingWizardView: View {
    @ObservedObject var navState: OnboardingNavigationState
    let onFinish: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var permissions = PermissionsMonitor()

    private var step: Int {
        get { navState.step }
        nonmutating set { navState.step = newValue }
    }

    private let stepTitles = ["Welcome", "Permissions", "Shortcuts", "Preferences"]

    private var canContinueCurrentStep: Bool {
        if step == 1 {
            return permissions.hasScreenRecording && permissions.hasAccessibility
        }
        return true
    }

    private func advanceStep() {
        permissions.refresh()
        withAnimation(.easeInOut(duration: 0.22)) {
            if step == 0 && permissions.hasScreenRecording && permissions.hasAccessibility {
                step = 2
            } else {
                step += 1
                if step == 1 {
                    UserDefaults.standard.set(true, forKey: "resumeOnboardingAfterPermissions")
                } else if step >= 2 {
                    UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
                }
            }
        }
    }

    private func relaunchApp() {
        UserDefaults.standard.set(true, forKey: "resumeOnboardingAfterPermissions")
        let bundleURL = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.45 && /usr/bin/open -n \"$1\"", "zapp-relaunch", bundleURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Minimal Native Stepper Bar
            HStack(spacing: 8) {
                ForEach(0..<stepTitles.count, id: \.self) { idx in
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(
                                    idx == step
                                        ? Color.accentColor
                                        : (idx < step ? Color.green : Color.secondary.opacity(0.24))
                                )
                                .frame(width: 20, height: 20)

                            Text(idx < step ? "✓" : "\(idx + 1)")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(idx <= step ? .white : .secondary)
                        }
                        Text(stepTitles[idx])
                            .font(.system(size: 12.5, weight: idx == step ? .semibold : .regular))
                            .foregroundColor(idx == step ? .primary : .secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if idx < stepTitles.count - 1 {
                        Rectangle()
                            .fill(idx < step ? Color.green.opacity(0.6) : Color.primary.opacity(0.14))
                            .frame(height: 1)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 12)

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)

            // Main Step Content
            Group {
                switch step {
                case 0:
                    WelcomeHeroStep()
                case 1:
                    permissionsStep
                case 2:
                    shortcutsStep
                default:
                    saveFlowStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 30)
            .padding(.vertical, 16)

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)

            // Always-Visible Footer Bar
            HStack(spacing: 10) {
                if step > 0 {
                    Button("Back") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if step == 2 && permissions.hasScreenRecording && permissions.hasAccessibility {
                                step = 0
                            } else {
                                step -= 1
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                }

                if step == 1 && !canContinueCurrentStep {
                    Button("Relaunch Zapp") {
                        relaunchApp()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Reset Toggles") {
                        permissions.resetStalePermissionsManually()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Runs `tccutil reset` on ungranted permissions to clear stale toggles from an older build")

                    Button("System Settings…") {
                        let pane = !permissions.hasScreenRecording ? "Privacy_ScreenCapture" : "Privacy_Accessibility"
                        permissions.openPrivacySettings(pane: pane)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                if step < 3 {
                    Button {
                        advanceStep()
                    } label: {
                        Text(step == 0 ? "Get Started" : "Continue")
                            .frame(minWidth: 92)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!canContinueCurrentStep)
                } else {
                    Button {
                        settings.hasCompletedOnboarding = true
                        NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
                        onFinish()
                    } label: {
                        Text("Finish Setup")
                            .frame(minWidth: 96)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
        }
        .frame(width: 640, height: 558)
        .background(
            VisualEffectBackground(material: .underWindowBackground, blendingMode: .behindWindow)
                .ignoresSafeArea()
        )
        .onAppear {
            permissions.resetStalePermissionsForNewBinaryIfNeeded()
            permissions.startPolling()
            if UserDefaults.standard.bool(forKey: "resumeOnboardingAfterPermissions") {
                UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
                permissions.refresh()
                if permissions.allGranted {
                    step = 2
                } else {
                    step = 1
                }
            }
        }
        .onChange(of: permissions.allGranted) { _, allGranted in
            if step == 1 && allGranted {
                UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
                withAnimation(.easeInOut(duration: 0.22)) {
                    step = 2
                }
            }
        }
        .onDisappear { permissions.stopPolling() }
    }

    // MARK: - Step 2: Permissions

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Permissions")
                .font(.title2.bold())
            Text("Grant screen capture, control, camera, and microphone access for all features.")
                .font(.subheadline)
                .foregroundColor(.secondary)

            if !permissions.hasScreenRecording {
                permissionRow(
                    symbol: "rectangle.dashed.badge.record",
                    title: "Screen Recording (Required)",
                    detail: permissions.screenRecordingNeedsSettings
                        ? "Enable Zapp in Screen Recording. If Zapp is already ON from an older build, remove it (–), re-add it, and click Relaunch Zapp."
                        : "Capture areas, windows, scrolling pages, and screen video.",
                    buttonTitle: permissions.screenRecordingNeedsSettings ? "Open Settings" : "Grant",
                    action: { permissions.requestScreenRecording() }
                )
            } else {
                grantedStatusRow("Screen Recording enabled")
            }

            if !permissions.hasAccessibility {
                permissionRow(
                    symbol: "hand.raised.circle",
                    title: "Accessibility / Device Control (Required)",
                    detail: permissions.accessibilityNeedsSettings
                        ? "Enable Zapp in Accessibility. If Zapp is already ON from an older build, remove it with (–) and re-enable it."
                        : "Required for scrolling capture and global keyboard shortcuts.",
                    buttonTitle: permissions.accessibilityNeedsSettings ? "Open Settings" : "Grant",
                    action: { permissions.requestAccessibility() }
                )
            } else {
                grantedStatusRow("Accessibility / Device Control enabled")
            }

            if !permissions.hasCamera {
                permissionRow(
                    symbol: "video.circle",
                    title: "Camera (Face Cam)",
                    detail: permissions.cameraNeedsSettings
                        ? "Enable Zapp in Privacy & Security → Camera to use shaped Face Cam overlays."
                        : "Show your camera in circles, cards, or custom shapes during recordings.",
                    buttonTitle: permissions.cameraNeedsSettings ? "Open Settings" : "Grant",
                    action: { permissions.requestCamera() }
                )
            } else {
                grantedStatusRow("Camera enabled")
            }

            if !permissions.hasMicrophone {
                permissionRow(
                    symbol: "mic.circle",
                    title: "Microphone (Voice Audio)",
                    detail: permissions.microphoneNeedsSettings
                        ? "Enable Zapp in Privacy & Security → Microphone to record voice narration."
                        : "Record your microphone alongside system audio in screen videos.",
                    buttonTitle: permissions.microphoneNeedsSettings ? "Open Settings" : "Grant",
                    action: { permissions.requestMicrophone() }
                )
            } else {
                grantedStatusRow("Microphone enabled")
            }

            if let msg = permissions.resetStatusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }

    private func grantedStatusRow(_ title: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.green.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.green.opacity(0.32), lineWidth: 1)
        )
        .cornerRadius(10)
    }

    private func permissionRow(
        symbol: String,
        title: String,
        detail: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 21))
                .foregroundColor(.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .cornerRadius(10)
    }

    // MARK: - Step 3: Shortcuts

    private var shortcutsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcuts")
                        .font(.title2.bold())
                    Text("Click any shortcut field to customize, or keep the defaults.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("macOS Shortcuts…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            List {
                ForEach([
                    HotkeyAction.areaCapture,
                    .fullscreenCapture,
                    .windowCapture,
                    .scrollingCapture,
                    .instantOCR,
                    .colorEyedropper,
                    .loadClipboard,
                    .clipboardHistory,
                    .captureLibrary,
                    .quickRecord
                ], id: \.self) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        HotkeyRecorderField(binding: Binding(
                            get: { settings.binding(for: action) },
                            set: { settings.setBinding($0, for: action) }
                        ))
                        .frame(width: 145)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .cornerRadius(10)
        }
    }

    // MARK: - Step 4: Preferences

    private var saveFlowStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Preferences")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("Save Folder")
                    .font(.headline)
                HStack {
                    Text(settings.saveFolderDisplayPath)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                        .cornerRadius(8)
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
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Esc Key Action")
                    .font(.headline)
                Picker("", selection: $settings.escBehavior) {
                    ForEach(EscBehavior.allCases) { b in
                        Text(b.title).tag(b)
                    }
                }
                .labelsHidden()
            }

            Toggle("Show preview thumbnail after capture", isOn: $settings.showPreviewThumbnail)
            Toggle("Launch at login", isOn: $settings.launchAtLogin)

            Spacer()
        }
    }
}

// MARK: - Clean Native macOS Welcome View (Step 1)

private struct WelcomeHeroStep: View {
    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 4)

            // Static App Icon — zero background glow, zero animation
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 72, height: 72)

            VStack(spacing: 4) {
                Text("Welcome to Zapp")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(.primary)

                Text("Native screenshot, recording, and clipboard utility for macOS.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                NativeFeatureRow(
                    symbol: "viewfinder",
                    title: "Capture & Scroll",
                    detail: "Area, window, fullscreen, scrolling capture, and Apple Vision OCR."
                )
                NativeFeatureRow(
                    symbol: "video",
                    title: "Record with Face Cam",
                    detail: "60fps MP4 or GIF with system audio, shaped camera overlay, and trimming."
                )
                NativeFeatureRow(
                    symbol: "list.clipboard",
                    title: "Clipboard Clips",
                    detail: "Save copied text, links, images, or docs and click any clip to copy."
                )
                NativeFeatureRow(
                    symbol: "pencil.and.outline",
                    title: "Annotate & Inspect",
                    detail: "Arrows, callouts, slice cutouts, redaction, backdrops, and pixel loupe."
                )
            }
            .frame(maxWidth: 480, alignment: .leading)
            .padding(.top, 4)

            Spacer(minLength: 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NativeFeatureRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .regular))
                .foregroundColor(.accentColor)
                .frame(width: 26, height: 26, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.primary)

                Text(detail)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
