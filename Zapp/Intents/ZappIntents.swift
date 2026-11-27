import AppIntents
import Foundation

@MainActor
private func ensureOnboardingCompleted() -> Bool {
    guard AppSettings.shared.isSetupComplete else {
        let initialStep = AppSettings.shared.hasCompletedOnboarding ? 1 : nil
        OnboardingWindowController.shared.show(initialStep: initialStep)
        return false
    }
    return true
}

struct ZappAreaCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Area Capture"
    static var description = IntentDescription("Capture a selected screen region with Zapp.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureArea() }
        return .result()
    }
}

struct ZappFullscreenCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Fullscreen Capture"
    static var description = IntentDescription("Capture the entire active display with Zapp.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureFullscreen() }
        return .result()
    }
}

struct ZappWindowCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Window Capture"
    static var description = IntentDescription("Pick and capture a specific window with Zapp.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureWindow() }
        return .result()
    }
}

struct ZappScrollingCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Scrolling Capture"
    static var description = IntentDescription("Auto-scroll and stitch a long page or document with Zapp.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureScrolling() }
        return .result()
    }
}

struct ZappOCRAreaIntent: AppIntent {
    static var title: LocalizedStringResource = "OCR Area"
    static var description = IntentDescription("Select an area to extract text or QR codes using Apple Vision.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureOCRArea() }
        return .result()
    }
}

struct ZappQuickRecordIntent: AppIntent {
    static var title: LocalizedStringResource = "Quick Screen Record"
    static var description = IntentDescription("Record a screen region as 60fps MP4 or GIF with Zapp.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureQuickRecord() }
        return .result()
    }
}

struct ZappClipboardLoadIntent: AppIntent {
    static var title: LocalizedStringResource = "Load Clipboard Image"
    static var description = IntentDescription("Open the image currently on the clipboard in Zapp Editor.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.loadFromClipboard() }
        return .result()
    }
}

struct ZappEyedropperIntent: AppIntent {
    static var title: LocalizedStringResource = "Color Eyedropper"
    static var description = IntentDescription("Pick a screen color directly to clipboard.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { CaptureEngine.shared.captureColorEyedropper() }
        return .result()
    }
}

struct ZappCaptureLibraryIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Capture Library"
    static var description = IntentDescription("Browse and search screenshots using Apple Vision OCR.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { HistoryLibraryWindowController.shared.show() }
        return .result()
    }
}

struct ZappClipboardHistoryIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Clipboard History"
    static var description = IntentDescription("Browse unlimited saved clipboard text, images, and files.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if ensureOnboardingCompleted() { ClipboardManagerWindowController.shared.show() }
        return .result()
    }
}

struct ZappShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ZappAreaCaptureIntent(),
            phrases: [
                "\(.applicationName) Area Capture",
                "Capture Area with \(.applicationName)"
            ],
            shortTitle: "Area Capture",
            systemImageName: "viewfinder"
        )
        AppShortcut(
            intent: ZappFullscreenCaptureIntent(),
            phrases: [
                "\(.applicationName) Fullscreen Capture",
                "Capture Fullscreen with \(.applicationName)"
            ],
            shortTitle: "Fullscreen Capture",
            systemImageName: "rectangle.inset.filled"
        )
        AppShortcut(
            intent: ZappWindowCaptureIntent(),
            phrases: [
                "\(.applicationName) Window Capture",
                "Capture Window with \(.applicationName)"
            ],
            shortTitle: "Window Capture",
            systemImageName: "macwindow"
        )
        AppShortcut(
            intent: ZappScrollingCaptureIntent(),
            phrases: [
                "\(.applicationName) Scrolling Capture",
                "Scroll Capture with \(.applicationName)"
            ],
            shortTitle: "Scrolling Capture",
            systemImageName: "scroll"
        )
        AppShortcut(
            intent: ZappOCRAreaIntent(),
            phrases: [
                "\(.applicationName) OCR",
                "\(.applicationName) OCR Area"
            ],
            shortTitle: "OCR Area",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: ZappQuickRecordIntent(),
            phrases: [
                "\(.applicationName) Quick Record",
                "Screen Record with \(.applicationName)"
            ],
            shortTitle: "Quick Record",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: ZappClipboardLoadIntent(),
            phrases: [
                "\(.applicationName) Load Clipboard"
            ],
            shortTitle: "Load Clipboard",
            systemImageName: "doc.on.clipboard"
        )
        AppShortcut(
            intent: ZappEyedropperIntent(),
            phrases: [
                "\(.applicationName) Color Eyedropper"
            ],
            shortTitle: "Eyedropper",
            systemImageName: "eyedropper"
        )
        AppShortcut(
            intent: ZappCaptureLibraryIntent(),
            phrases: [
                "\(.applicationName) Capture Library"
            ],
            shortTitle: "Capture Library",
            systemImageName: "photo.stack"
        )
        AppShortcut(
            intent: ZappClipboardHistoryIntent(),
            phrases: [
                "\(.applicationName) Clipboard History"
            ],
            shortTitle: "Clipboard History",
            systemImageName: "list.clipboard"
        )
    }
}
