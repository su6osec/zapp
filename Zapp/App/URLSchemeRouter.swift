import Cocoa
import UniformTypeIdentifiers

@MainActor
enum URLSchemeRouter {
    static func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "zapp" else { return }
        let command = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()

        if command == "onboarding" || command == "setup" {
            let initialStep = AppSettings.shared.hasCompletedOnboarding ? 1 : nil
            OnboardingWindowController.shared.show(initialStep: initialStep)
            return
        }

        guard AppSettings.shared.isSetupComplete else {
            let initialStep = AppSettings.shared.hasCompletedOnboarding ? 1 : nil
            OnboardingWindowController.shared.show(initialStep: initialStep)
            return
        }

        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let params = Dictionary(uniqueKeysWithValues: queryItems.compactMap { item in
            item.value.map { (item.name.lowercased(), $0) }
        })

        switch command {
        case "area", "capture":
            CaptureEngine.shared.captureArea()
        case "fullscreen", "full":
            CaptureEngine.shared.captureFullscreen()
        case "window":
            CaptureEngine.shared.captureWindow()
        case "scroll", "scrolling":
            CaptureEngine.shared.captureScrolling()
        case "ocr":
            CaptureEngine.shared.captureOCRArea()
        case "eyedropper", "color":
            CaptureEngine.shared.captureColorEyedropper()
        case "library":
            HistoryLibraryWindowController.shared.show()
        case "cliphistory", "clipboard-history":
            ClipboardManagerWindowController.shared.show()
        case "record":
            CaptureEngine.shared.captureQuickRecord()
        case "record-window":
            CaptureEngine.shared.captureRecordWindow()
        case "record-fullscreen":
            CaptureEngine.shared.captureRecordFullscreen()
        case "repeat":
            CaptureEngine.shared.repeatLastArea()
        case "clipboard":
            CaptureEngine.shared.loadFromClipboard()
        case "open":
            if let path = params["path"] ?? params["file"] {
                let candidate = URL(fileURLWithPath: path).standardizedFileURL
                let uti = try? candidate.resourceValues(forKeys: [.contentTypeKey]).contentType
                if FileManager.default.isReadableFile(atPath: candidate.path),
                   uti?.conforms(to: .image) == true {
                    CaptureEngine.shared.openFile(url: candidate)
                } else {
                    CaptureEngine.shared.openFilePanel()
                }
            } else {
                CaptureEngine.shared.openFilePanel()
            }
        case "history":
            CaptureEngine.shared.restoreLatestFromHistory()
        case "settings", "preferences":
            SettingsWindowController.shared.show()
        case "about":
            AboutUpdateWindowController.shared.show()
        case "check-updates":
            AboutUpdateWindowController.shared.show()
            GitHubUpdateManager.shared.checkForUpdates(userInitiated: true)
        default:
            CaptureEngine.shared.bringEditorToFrontOrOpenLatest()
        }
    }
}
