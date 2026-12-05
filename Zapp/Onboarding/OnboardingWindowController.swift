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
    private(set) static var isWindowVisible = false
    private let navState = OnboardingNavigationState()

    private init() {
        let nav = navState
        let hosting = NSHostingController(rootView: OnboardingWizardView(navState: nav) {
            UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
            OnboardingWindowController.shared.close()
        })
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 548),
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
        win.minSize = NSSize(width: 780, height: 548)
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
        Self.isWindowVisible = false
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }

    func show(initialStep: Int? = nil) {
        Self.isWindowVisible = true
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
    ///
    /// This only ever runs when Zapp is launched from the copy LaunchServices has registered for
    /// its bundle ID. `tccutil reset <service> <bundleID>` is keyed by **bundle ID**, not by path,
    /// so a secondary copy (an Xcode/DerivedData build, a DMG, an archive unpacked to Downloads)
    /// reports `preflight == false` for permissions that are validly granted to the installed copy.
    /// Running the reset from such a copy would silently revoke the user's real grants — which is
    /// exactly how a working install lost its Accessibility permission.
    func resetStalePermissionsForNewBinaryIfNeeded() {
        guard Self.isRunningFromRegisteredInstall else { return }

        let stamp = Self.currentBinaryStamp()
        let prev = UserDefaults.standard.string(forKey: Self.resetStampKey)
        guard prev != stamp else { return }
        UserDefaults.standard.set(stamp, forKey: Self.resetStampKey)

        refresh()
        guard !hasScreenRecording || !hasAccessibility else { return }
        resetUngrantedPermissionsViaTCCUtil(announceResult: false)
    }

    /// True when `Bundle.main` is the app LaunchServices would launch for this bundle ID.
    static var isRunningFromRegisteredInstall: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return false }
        let local = Bundle.main.bundleURL.standardizedFileURL.path
        // Nothing registered yet (first ever launch): the copy we are running *is* the install.
        guard let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return local.hasSuffix(".app")
        }
        return registered.standardizedFileURL.path == local
    }

    func resetStalePermissionsManually() {
        UserDefaults.standard.removeObject(forKey: "lastResetBinarySignature")
        UserDefaults.standard.set(false, forKey: "resumeOnboardingAfterPermissions")
        screenRecordingPrompted = false
        accessibilityPrompted = false
        screenRecordingNeedsSettings = false
        accessibilityNeedsSettings = false
        refresh()
        resetUngrantedPermissionsViaTCCUtil(announceResult: true)
    }

    private func resetUngrantedPermissionsViaTCCUtil(announceResult: Bool) {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else { return }

        // Only ever name the specific services this app actually inspects.
        // When user explicitly clicks Reset Toggles, reset all 4 app permission toggles so
        // stale ON toggles left by an earlier install clear cleanly.
        var list: [String] = []
        if announceResult {
            list = ["ScreenCapture", "Accessibility", "PostEvent", "Camera", "Microphone"]
        } else {
            if !hasScreenRecording { list.append("ScreenCapture") }
            if !hasAccessibility {
                list.append("Accessibility")
                list.append("PostEvent")
            }
            if !hasCamera && cameraNeedsSettings { list.append("Camera") }
            if !hasMicrophone && microphoneNeedsSettings { list.append("Microphone") }
        }
        let services = list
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

    private struct StepMeta {
        let title: String
        let subtitle: String
        let symbol: String
    }

    private let steps: [StepMeta] = [
        StepMeta(title: "Overview", subtitle: "Quick capabilities", symbol: "app.badge"),
        StepMeta(title: "Permissions", subtitle: "Access order", symbol: "checkmark.shield"),
        StepMeta(title: "Shortcuts", subtitle: "Global hotkeys", symbol: "command"),
        StepMeta(title: "Preferences", subtitle: "Save & launch", symbol: "slider.horizontal.3"),
    ]

    private var canContinueCurrentStep: Bool {
        if step == 1 {
            return permissions.hasScreenRecording && permissions.hasAccessibility
        }
        return true
    }

    private var requiredPermissionsGranted: Bool {
        permissions.hasScreenRecording && permissions.hasAccessibility
    }

    private func canSelectStep(_ idx: Int) -> Bool {
        if idx == step || idx == 0 || idx == 1 { return true }
        return requiredPermissionsGranted || idx <= step
    }

    private func advanceStep() {
        permissions.refresh()
        withAnimation(.easeInOut(duration: 0.2)) {
            if step == 0 && requiredPermissionsGranted {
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
        HStack(spacing: 0) {
            // Left Frosted macOS Sidebar
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Zapp")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text("Setup Guide")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 40)
                .padding(.bottom, 18)

                VStack(spacing: 4) {
                    ForEach(0..<steps.count, id: \.self) { idx in
                        sidebarRow(idx: idx, item: steps[idx])
                    }
                }
                .padding(.horizontal, 10)

                Spacer()

                // Compact live permission readiness summary in sidebar footer
                VStack(alignment: .leading, spacing: 6) {
                    Divider().opacity(0.4)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(permissions.hasAccessibility ? Color.green : Color.orange)
                            .frame(width: 6.5, height: 6.5)
                        Text("Accessibility")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(permissions.hasAccessibility ? "Ready" : "Pending")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(permissions.hasAccessibility ? .green : .secondary)
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(permissions.hasScreenRecording ? Color.green : Color.orange)
                            .frame(width: 6.5, height: 6.5)
                        Text("Screen Capture")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(permissions.hasScreenRecording ? "Ready" : "Pending")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(permissions.hasScreenRecording ? .green : .secondary)
                    }
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.75))
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .frame(width: 214)
            .frame(maxHeight: .infinity)
            .background(
                VisualEffectBackground(material: .sidebar, blendingMode: .behindWindow)
                    .ignoresSafeArea()
            )

            Rectangle()
                .fill(Color.primary.opacity(0.11))
                .frame(width: 0.5)

            // Right Frosted Detail Content Pane
            VStack(spacing: 0) {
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
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 26)
                .padding(.top, 26)
                .padding(.bottom, 16)

                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)

                // Docked Bottom Bar
                HStack(spacing: 8) {
                    if step > 0 {
                        Button("Back") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if step == 2 && requiredPermissionsGranted {
                                    step = 0
                                } else {
                                    step -= 1
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()

                    if step < 3 {
                        Button {
                            advanceStep()
                        } label: {
                            Text(step == 0 ? "Get Started" : "Continue")
                                .frame(minWidth: 90)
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
                .padding(.horizontal, 24)
                .padding(.vertical, 13)
                .background(Color.primary.opacity(0.025))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                VisualEffectBackground(material: .underWindowBackground, blendingMode: .behindWindow)
                    .ignoresSafeArea()
            )
        }
        .frame(width: 780, height: 548)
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
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 2
                }
            }
        }
        .onDisappear { permissions.stopPolling() }
    }

    private func sidebarRow(idx: Int, item: StepMeta) -> some View {
        let selected = idx == step
        let completed = idx < step || (idx == 1 && requiredPermissionsGranted)
        let allowed = canSelectStep(idx)

        return Button {
            guard allowed else { return }
            withAnimation(.easeInOut(duration: 0.16)) {
                step = idx
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: completed && !selected ? "checkmark.circle.fill" : item.symbol)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(
                        selected ? .accentColor : (completed ? .green : .secondary)
                    )
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                        .foregroundColor(allowed ? .primary : .secondary.opacity(0.55))
                    Text(item.subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(allowed ? 0.85 : 0.45))
                }

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
    }

    // MARK: - Step 2: Permissions (Instant First, Screen Recording LAST)

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Permissions")
                        .font(.system(size: 20, weight: .bold))
                    Text("Enable permissions below; Screen Recording last.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    permissions.resetStalePermissionsManually()
                } label: {
                    Label("Reset Toggles", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reset stale permission toggles and settings from a previous Zapp install")
            }

            VStack(spacing: 8) {
                // Camera
                if !permissions.hasCamera {
                    permissionRow(
                        symbol: "video.circle",
                        title: "Camera",
                        detail: "Face Cam overlay during recordings.",
                        buttonTitle: permissions.cameraNeedsSettings ? "Open Settings" : "Grant",
                        isRestartWarning: false,
                        action: { permissions.requestCamera() }
                    )
                } else {
                    grantedStatusRow("Camera enabled")
                }

                // Microphone
                if !permissions.hasMicrophone {
                    permissionRow(
                        symbol: "mic.circle",
                        title: "Microphone",
                        detail: "Record voice with screen audio.",
                        buttonTitle: permissions.microphoneNeedsSettings ? "Open Settings" : "Grant",
                        isRestartWarning: false,
                        action: { permissions.requestMicrophone() }
                    )
                } else {
                    grantedStatusRow("Microphone enabled")
                }

                // Accessibility
                if !permissions.hasAccessibility {
                    permissionRow(
                        symbol: "hand.raised.circle",
                        title: "Accessibility",
                        detail: "Scrolling capture and global shortcuts.",
                        buttonTitle: permissions.accessibilityNeedsSettings ? "Open Settings" : "Grant",
                        isRestartWarning: false,
                        action: { permissions.requestAccessibility() }
                    )
                } else {
                    grantedStatusRow("Accessibility enabled")
                }

                // Screen Recording (LAST — prompts Zapp quit & reopen)
                if !permissions.hasScreenRecording {
                    permissionRow(
                        symbol: "rectangle.dashed.badge.record",
                        title: "Screen Recording",
                        detail: "Capture screen, windows, and video.",
                        buttonTitle: permissions.screenRecordingNeedsSettings ? "Open Settings" : "Grant",
                        isRestartWarning: true,
                        action: { permissions.requestScreenRecording() }
                    )
                } else {
                    grantedStatusRow("Screen Recording enabled")
                }
            }
            .padding(.top, 2)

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
                .font(.system(size: 14))
                .foregroundColor(.green)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
            Spacer()
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8.5)
        .background(Color.green.opacity(0.09))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .stroke(Color.green.opacity(0.28), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
    }

    private func permissionRow(
        symbol: String,
        title: String,
        detail: String,
        buttonTitle: String,
        isRestartWarning: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundColor(isRestartWarning ? .orange : .accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isRestartWarning ? Color.orange.opacity(0.32) : Color.primary.opacity(0.11), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Step 3: Shortcuts

    private var shortcutsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcuts")
                        .font(.system(size: 20, weight: .bold))
                    Text("Click any shortcut field to customize, or keep defaults.")
                        .font(.system(size: 12))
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
                            .font(.system(size: 12.5))
                        Spacer()
                        HotkeyRecorderField(binding: Binding(
                            get: { settings.binding(for: action) },
                            set: { settings.setBinding($0, for: action) }
                        ))
                        .frame(width: 142)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    // MARK: - Step 4: Preferences

    private var saveFlowStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Preferences")
                    .font(.system(size: 20, weight: .bold))
                Text("Configure where captures go and how Zapp behaves.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Save Folder")
                        .font(.system(size: 12.5, weight: .semibold))
                    HStack(spacing: 8) {
                        Text(settings.saveFolderDisplayPath)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            if panel.runModal() == .OK, let url = panel.url {
                                try? settings.setSaveFolderURL(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(14)

                Divider().opacity(0.45)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Esc Key Action")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Behavior when pressing Escape in the preview editor.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $settings.escBehavior) {
                        ForEach(EscBehavior.allCases) { b in
                            Text(b.title).tag(b)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }
                .padding(14)

                Divider().opacity(0.45)

                Toggle("Show preview thumbnail after capture", isOn: $settings.showPreviewThumbnail)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                Divider().opacity(0.45)

                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                    .font(.system(size: 12.5))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Spacer()
        }
    }
}

// MARK: - Clean Native macOS Welcome View (Step 1)

private struct WelcomeHeroStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 54, height: 54)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Zapp")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.primary)
                    Text("Fast, native capture, annotation, recording, and clipboard workspace for macOS.")
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)

            VStack(spacing: 0) {
                NativeFeatureRow(
                    symbol: "viewfinder",
                    title: "Capture & Scrolling Stitch",
                    detail: "Area, window, fullscreen, vertical scrolling capture, and Apple Vision OCR."
                )
                Divider().opacity(0.42).padding(.leading, 48)
                NativeFeatureRow(
                    symbol: "record.circle",
                    title: "60fps Record with Live Tools",
                    detail: "MP4 or GIF recording with Face Cam, live arrows, shapes, step counters, and trim."
                )
                Divider().opacity(0.42).padding(.leading, 48)
                NativeFeatureRow(
                    symbol: "pencil.and.outline",
                    title: "Clean Editor & Chrome Frames",
                    detail: "Frameless or macOS window chrome, crop, slices, redaction, and 3x pixel loupe."
                )
                Divider().opacity(0.42).padding(.leading, 48)
                NativeFeatureRow(
                    symbol: "list.clipboard",
                    title: "Clipboard Clips & OCR Library",
                    detail: "Instant searchable capture history and saved text, images, links, or documents."
                )
            }
            .background(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.11), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("Everything runs locally on your Mac — zero cloud uploads or telemetry.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }
            .padding(.top, 2)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct NativeFeatureRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundColor(.accentColor)
                .frame(width: 24, height: 24, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)

                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11.5)
    }
}
