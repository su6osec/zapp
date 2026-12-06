import Cocoa
import ApplicationServices
import Carbon.HIToolbox
import Combine
import ServiceManagement

enum EscBehavior: String, CaseIterable, Codable, Identifiable {
    case close = "close"
    case copyAndClose = "copyAndClose"
    case saveAndClose = "saveAndClose"
    case copySaveAndClose = "copySaveAndClose"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .close: return "Close Editor"
        case .copyAndClose: return "Copy to Clipboard & Close"
        case .saveAndClose: return "Save to Folder & Close"
        case .copySaveAndClose: return "Copy, Save & Close"
        }
    }
}

enum WindowCaptureBackdropMode: String, CaseIterable, Codable, Identifiable {
    case transparentShadow = "transparentShadow"
    case trimmedShadowless = "trimmedShadowless"
    case solidColor = "solidColor"
    case desktopWallpaper = "desktopWallpaper"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .transparentShadow: return "Transparent + Native Shadow"
        case .trimmedShadowless: return "Trimmed Shadowless"
        case .solidColor: return "Solid Color Backdrop"
        case .desktopWallpaper: return "Desktop Wallpaper Backdrop"
        }
    }
}

enum MenuBarClickMode: String, CaseIterable, Codable, Identifiable {
    case openMenu = "openMenu"
    case leftClickAreaRightClickMenu = "leftClickAreaRightClickMenu"
    case rightClickAreaLeftClickMenu = "rightClickAreaLeftClickMenu"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openMenu: return "Click Opens Menu"
        case .leftClickAreaRightClickMenu: return "Left: Area • Right: Menu"
        case .rightClickAreaLeftClickMenu: return "Right: Area • Left: Menu"
        }
    }
}

enum QuitConfirmationChoice: String, CaseIterable, Codable, Identifiable {
    case ask = "ask"
    case closeWindow = "closeWindow"
    case quitApp = "quitApp"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return "Always Ask"
        case .closeWindow: return "Close Active Window"
        case .quitApp: return "Quit Zapp"
        }
    }
}

enum ExportFormatMode: String, CaseIterable, Codable, Identifiable {
    case auto = "auto"
    case png = "png"
    case jpeg = "jpeg"
    case webp = "webp"
    case heic = "heic"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Smart Auto (PNG / JPEG)"
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .webp: return "WebP"
        case .heic: return "HEIC"
        }
    }
}

enum FilenameTag: String, CaseIterable, Codable, Identifiable {
    case dateTime = "dateTime"
    case date = "date"
    case time = "time"
    case number = "number"
    case app = "app"
    case mediaType = "mediaType"
    case resolution = "resolution"
    case zapp = "zapp"
    case yearMonth = "yearMonth"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateTime: return "Date & Time"
        case .date: return "Date"
        case .time: return "Time"
        case .number: return "Number"
        case .app: return "App"
        case .mediaType: return "Type"
        case .resolution: return "Size"
        case .zapp: return "Zapp"
        case .yearMonth: return "Month"
        }
    }

    var symbolName: String {
        switch self {
        case .dateTime: return "calendar.badge.clock"
        case .date: return "calendar"
        case .time: return "clock"
        case .number: return "number"
        case .app: return "macwindow"
        case .mediaType: return "photo.on.rectangle"
        case .resolution: return "aspectratio"
        case .zapp: return "bolt.fill"
        case .yearMonth: return "calendar.day.timeline.left"
        }
    }

    var tokenString: String {
        switch self {
        case .dateTime: return "{date} at {time}"
        case .date: return "{date}"
        case .time: return "{time}"
        case .number: return "{number}"
        case .app: return "{app}"
        case .mediaType: return "{type}"
        case .resolution: return "{w}x{h}"
        case .zapp: return "Zapp"
        case .yearMonth: return "{month}"
        }
    }
}

enum FilenamePreset: String, CaseIterable, Codable, Identifiable {
    case nameDateTime = "nameDateTime"
    case nameNumber = "nameNumber"
    case nameDate = "nameDate"
    case nameTime = "nameTime"
    case nameAppDateTime = "nameAppDateTime"
    case nameNumberDate = "nameNumberDate"
    case nameTypeSize = "nameTypeSize"
    case custom = "custom"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nameDateTime: return "Date & Time"
        case .nameNumber: return "Number (001, 002…)"
        case .nameDate: return "Date"
        case .nameTime: return "Time"
        case .nameAppDateTime: return "App + Date & Time"
        case .nameNumberDate: return "Number + Date"
        case .nameTypeSize: return "Type + Resolution"
        case .custom: return "Custom…"
        }
    }

    var defaultTags: [FilenameTag] {
        switch self {
        case .nameDateTime: return [.dateTime]
        case .nameNumber: return [.number]
        case .nameDate: return [.date]
        case .nameTime: return [.time]
        case .nameAppDateTime: return [.app, .dateTime]
        case .nameNumberDate: return [.number, .date]
        case .nameTypeSize: return [.mediaType, .resolution]
        case .custom: return [.dateTime]
        }
    }
}

enum KeystrokeHUDSize: String, CaseIterable, Codable, Identifiable {
    case compact = "compact"
    case standard = "standard"
    case extraLarge = "extraLarge"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Large (Default)"
        case .extraLarge: return "Extra Large"
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .compact: return 22
        case .standard: return 28
        case .extraLarge: return 36
        }
    }

    var capHeight: CGFloat {
        switch self {
        case .compact: return 44
        case .standard: return 56
        case .extraLarge: return 68
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .compact: return 13
        case .standard: return 17
        case .extraLarge: return 21
        }
    }

    var capGap: CGFloat {
        switch self {
        case .compact: return 8
        case .standard: return 10
        case .extraLarge: return 12
        }
    }

    var containerPadding: CGFloat {
        switch self {
        case .compact: return 10
        case .standard: return 12
        case .extraLarge: return 14
        }
    }
}

enum KeystrokeSoundStyle: String, CaseIterable, Codable, Identifiable {
    case mechanical = "mechanical"
    case softPop = "softPop"
    case typewriter = "typewriter"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mechanical: return "Mechanical Click"
        case .softPop: return "Soft Key"
        case .typewriter: return "Crisp Tick"
        }
    }
}

enum FilenameSeparator: String, CaseIterable, Codable, Identifiable {
    case space = "space"
    case dash = "dash"
    case underscore = "underscore"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .space: return "Space"
        case .dash: return "-"
        case .underscore: return "_"
        }
    }

    var character: String {
        switch self {
        case .space: return " "
        case .dash: return "-"
        case .underscore: return "_"
        }
    }
}

struct HotkeyBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var isEnabled: Bool

    var displayString: String {
        guard isEnabled, keyCode != UInt32.max else { return "Not Set" }
        var parts = ""
        if modifiers & UInt32(controlKey) != 0 { parts += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { parts += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { parts += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { parts += "⌘" }
        parts += KeyCodeMapper.string(for: keyCode)
        return parts
    }

    var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard isEnabled, keyCode != UInt32.max,
              let key = KeyCodeMapper.menuKeyEquivalentString(for: keyCode) else {
            return nil
        }
        return (key, KeyCodeMapper.modifierFlags(from: modifiers))
    }

    static let empty = HotkeyBinding(keyCode: UInt32.max, modifiers: 0, isEnabled: false)
}

enum HotkeyAction: String, CaseIterable, Codable, Identifiable {
    case areaCapture
    case fullscreenCapture
    case windowCapture
    case scrollingCapture
    case instantOCR
    case loadClipboard
    case quickRecord
    case repeatArea
    case colorEyedropper
    case captureLibrary
    case clipboardHistory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .areaCapture: return "Capture Area"
        case .fullscreenCapture: return "Capture Fullscreen"
        case .windowCapture: return "Capture Window"
        case .scrollingCapture: return "Scrolling Capture"
        case .instantOCR: return "Instant OCR Area"
        case .loadClipboard: return "Load from Clipboard"
        case .quickRecord: return "Quick Screen Record"
        case .repeatArea: return "Repeat Last Area"
        case .colorEyedropper: return "Color Eyedropper"
        case .captureLibrary: return "Capture Library"
        case .clipboardHistory: return "Clipboard Clips"
        }
    }

    var defaultBinding: HotkeyBinding {
        switch self {
        case .areaCapture:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .fullscreenCapture:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .windowCapture:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .scrollingCapture:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .instantOCR:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .loadClipboard:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey), isEnabled: true)
        case .quickRecord:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(cmdKey | shiftKey), isEnabled: true)
        case .repeatArea:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .colorEyedropper:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .captureLibrary:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        case .clipboardHistory:
            return HotkeyBinding(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | shiftKey), isEnabled: true)
        }
    }
}

enum KeyCodeMapper {
    static func string(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Escape: return "⎋"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default: return "Key(\(keyCode))"
        }
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }

    static func modifierFlags(from carbon: UInt32) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbon & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbon & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbon & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }

    static func menuKeyEquivalentString(for keyCode: UInt32) -> String? {
        switch Int(keyCode) {
        case kVK_Space: return " "
        case kVK_Return: return "\r"
        case kVK_Escape: return "\u{1B}"
        case kVK_Tab: return "\t"
        case kVK_Delete: return "\u{08}"
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
             kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
             kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12:
            return nil
        default:
            let s = string(for: keyCode)
            guard s.count == 1 else { return nil }
            return s.lowercased()
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard
    private var activeSecurityScopedURL: URL?

    @Published var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: "hasCompletedOnboarding") }
    }

    static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    static var hasRequiredPermissions: Bool {
        hasScreenRecordingPermission && hasAccessibilityPermission
    }

    /// True only once the user has completed onboarding AND macOS grants Screen Recording + Accessibility.
    var isSetupComplete: Bool {
        hasCompletedOnboarding && Self.hasRequiredPermissions
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "launchAtLogin")
            updateLoginItem(enabled: launchAtLogin)
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var showDockIconWhenActive: Bool {
        didSet {
            defaults.set(showDockIconWhenActive, forKey: "showDockIconWhenActive")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var menuBarClickMode: MenuBarClickMode {
        didSet { defaults.set(menuBarClickMode.rawValue, forKey: "menuBarClickMode") }
    }
    @Published var showPreviewThumbnail: Bool {
        didSet { defaults.set(showPreviewThumbnail, forKey: "showPreviewThumbnail") }
    }
    @Published var toastDuration: Double {
        didSet { defaults.set(toastDuration, forKey: "toastDuration") }
    }
    @Published var useNativeNotificationFallback: Bool {
        didSet { defaults.set(useNativeNotificationFallback, forKey: "useNativeNotificationFallback") }
    }
    @Published var escBehavior: EscBehavior {
        didSet { defaults.set(escBehavior.rawValue, forKey: "escBehavior") }
    }
    @Published var quitChoice: QuitConfirmationChoice {
        didSet { defaults.set(quitChoice.rawValue, forKey: "quitChoice") }
    }
    @Published var windowCaptureMode: WindowCaptureBackdropMode {
        didSet { defaults.set(windowCaptureMode.rawValue, forKey: "windowCaptureMode") }
    }
    @Published var screenshotCornerRadius: CGFloat {
        didSet { defaults.set(Double(screenshotCornerRadius), forKey: "screenshotCornerRadius") }
    }
    @Published var screenshotShadowRadius: CGFloat {
        didSet { defaults.set(Double(screenshotShadowRadius), forKey: "screenshotShadowRadius") }
    }
    @Published var windowSolidColorHex: String {
        didSet { defaults.set(windowSolidColorHex, forKey: "windowSolidColorHex") }
    }
    @Published var reverseScrollDirection: Bool {
        didSet { defaults.set(reverseScrollDirection, forKey: "reverseScrollDirection") }
    }
    @Published var filenameTemplate: String {
        didSet { defaults.set(filenameTemplate, forKey: "filenameTemplate") }
    }
    @Published var filenamePrefix: String {
        didSet {
            defaults.set(filenamePrefix, forKey: "filenamePrefix")
            syncFilenameTemplateString()
        }
    }
    @Published var filenamePreset: FilenamePreset {
        didSet {
            defaults.set(filenamePreset.rawValue, forKey: "filenamePreset")
            syncFilenameTemplateString()
        }
    }
    @Published var filenameCustomTags: [FilenameTag] {
        didSet {
            defaults.set(filenameCustomTags.map(\.rawValue), forKey: "filenameCustomTags")
            syncFilenameTemplateString()
        }
    }
    @Published var filenameSeparator: FilenameSeparator {
        didSet {
            defaults.set(filenameSeparator.rawValue, forKey: "filenameSeparator")
            syncFilenameTemplateString()
        }
    }
    @Published var filenameNextNumber: Int {
        didSet { defaults.set(max(1, filenameNextNumber), forKey: "filenameNextNumber") }
    }

    var effectiveFilenameTags: [FilenameTag] {
        filenamePreset == .custom ? filenameCustomTags : filenamePreset.defaultTags
    }

    private func syncFilenameTemplateString() {
        let sep = filenameSeparator.character
        let tags = effectiveFilenameTags.map(\.tokenString)
        let prefix = filenamePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = (prefix.isEmpty ? [] : [prefix]) + tags
        let built = all.joined(separator: sep)
        if !built.isEmpty && filenameTemplate != built {
            filenameTemplate = built
        }
    }
    @Published var exportFormat: ExportFormatMode {
        didSet { defaults.set(exportFormat.rawValue, forKey: "exportFormat") }
    }
    @Published var downscaleTo1x: Bool {
        didSet { defaults.set(downscaleTo1x, forKey: "downscaleTo1x") }
    }
    @Published var preserveSaveAsCase: Bool {
        didSet { defaults.set(preserveSaveAsCase, forKey: "preserveSaveAsCase") }
    }
    @Published var ocrLanguages: [String] {
        didSet { defaults.set(ocrLanguages, forKey: "ocrLanguages") }
    }
    @Published var ocrRemoveLineBreaks: Bool {
        didSet { defaults.set(ocrRemoveLineBreaks, forKey: "ocrRemoveLineBreaks") }
    }
    @Published var ocrCleanDoubleSpaces: Bool {
        didSet { defaults.set(ocrCleanDoubleSpaces, forKey: "ocrCleanDoubleSpaces") }
    }
    @Published var recordingFormat: String {
        didSet { defaults.set(recordingFormat, forKey: "recordingFormat") }
    }
    @Published var showSelectionActionBar: Bool {
        didSet { defaults.set(showSelectionActionBar, forKey: "showSelectionActionBar") }
    }
    @Published var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: "recordSystemAudio") }
    }
    @Published var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: "recordMicrophone") }
    }
    @Published var recordCountdownEnabled: Bool {
        didSet { defaults.set(recordCountdownEnabled, forKey: "recordCountdownEnabled") }
    }
    /// Recording output quality: "auto", "1080", "4k" or "best". Drives bitrate and output size.
    @Published var recordQuality: String {
        didSet { defaults.set(recordQuality, forKey: "recordQuality") }
    }
    @Published var recordClickHighlight: Bool {
        didSet { defaults.set(recordClickHighlight, forKey: "recordClickHighlight") }
    }
    @Published var recordKeystrokeHUD: Bool {
        didSet { defaults.set(recordKeystrokeHUD, forKey: "recordKeystrokeHUD") }
    }
    @Published var recordKeystrokeSize: KeystrokeHUDSize {
        didSet {
            defaults.set(recordKeystrokeSize.rawValue, forKey: "recordKeystrokeSize")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var recordKeystrokeSound: Bool {
        didSet {
            defaults.set(recordKeystrokeSound, forKey: "recordKeystrokeSound")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var recordKeystrokeSoundStyle: KeystrokeSoundStyle {
        didSet {
            defaults.set(recordKeystrokeSoundStyle.rawValue, forKey: "recordKeystrokeSoundStyle")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var recordWebcamBubble: Bool {
        didSet { defaults.set(recordWebcamBubble, forKey: "recordWebcamBubble") }
    }
    @Published var webcamShape: WebcamShape {
        didSet {
            defaults.set(webcamShape.rawValue, forKey: "webcamShape")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var webcamBorderStyle: WebcamBorderStyle {
        didSet {
            defaults.set(webcamBorderStyle.rawValue, forKey: "webcamBorderStyle")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var webcamBubbleSize: WebcamBubbleSize {
        didSet {
            defaults.set(webcamBubbleSize.rawValue, forKey: "webcamBubbleSize")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var webcamCustomExtent: CGFloat {
        didSet {
            defaults.set(webcamCustomExtent, forKey: "webcamCustomExtent")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var webcamMirrorVideo: Bool {
        didSet {
            defaults.set(webcamMirrorVideo, forKey: "webcamMirrorVideo")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var webcamDeviceID: String {
        didSet { defaults.set(webcamDeviceID, forKey: "webcamDeviceID") }
    }
    @Published var showVideoTrimmerAfterRecord: Bool {
        didSet { defaults.set(showVideoTrimmerAfterRecord, forKey: "showVideoTrimmerAfterRecord") }
    }
    @Published var clipboardAutoPaste: Bool {
        didSet { defaults.set(clipboardAutoPaste, forKey: "clipboardAutoPaste") }
    }
    @Published var clipboardIgnoreConcealed: Bool {
        didSet { defaults.set(clipboardIgnoreConcealed, forKey: "clipboardIgnoreConcealed") }
    }
    @Published var clipboardMaskConcealed: Bool {
        didSet { defaults.set(clipboardMaskConcealed, forKey: "clipboardMaskConcealed") }
    }
    @Published var clipboardMaxCount: Int {
        didSet {
            defaults.set(clipboardMaxCount, forKey: "clipboardMaxCount")
            NotificationCenter.default.post(name: .zappSettingsChanged, object: nil)
        }
    }
    @Published var autoCheckUpdates: Bool {
        didSet { defaults.set(autoCheckUpdates, forKey: "autoCheckUpdates") }
    }
    @Published var hotkeyBindings: [HotkeyAction: HotkeyBinding] {
        didSet {
            let encoded = Dictionary(uniqueKeysWithValues: hotkeyBindings.map { ($0.key.rawValue, $0.value) })
            if let data = try? JSONEncoder().encode(encoded) {
                defaults.set(data, forKey: "hotkeyBindings")
            }
            NotificationCenter.default.post(name: .zappHotkeysChanged, object: nil)
        }
    }
    @Published var lastAreaRect: CGRect? {
        didSet {
            if let r = lastAreaRect {
                defaults.set(NSStringFromRect(r), forKey: "lastAreaRect")
            }
        }
    }

    private init() {
        hasCompletedOnboarding = defaults.bool(forKey: "hasCompletedOnboarding")
        launchAtLogin = false
        showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        showDockIconWhenActive = defaults.object(forKey: "showDockIconWhenActive") as? Bool ?? true
        menuBarClickMode = MenuBarClickMode(rawValue: defaults.string(forKey: "menuBarClickMode") ?? "") ?? .openMenu
        showPreviewThumbnail = defaults.object(forKey: "showPreviewThumbnail") as? Bool ?? false
        toastDuration = defaults.object(forKey: "toastDuration") as? Double ?? 2.2
        useNativeNotificationFallback = defaults.object(forKey: "useNativeNotificationFallback") as? Bool ?? false
        escBehavior = EscBehavior(rawValue: defaults.string(forKey: "escBehavior") ?? "") ?? .close
        quitChoice = QuitConfirmationChoice(rawValue: defaults.string(forKey: "quitChoice") ?? "") ?? .ask
        windowCaptureMode = WindowCaptureBackdropMode(rawValue: defaults.string(forKey: "windowCaptureMode") ?? "") ?? .transparentShadow
        screenshotCornerRadius = (defaults.object(forKey: "screenshotCornerRadius") as? Double).map { CGFloat($0) } ?? 24.0
        screenshotShadowRadius = (defaults.object(forKey: "screenshotShadowRadius") as? Double).map { CGFloat($0) } ?? 28.0
        windowSolidColorHex = defaults.string(forKey: "windowSolidColorHex") ?? "#1E293B"
        reverseScrollDirection = defaults.bool(forKey: "reverseScrollDirection")
        filenamePrefix = defaults.string(forKey: "filenamePrefix") ?? "Zapp"
        filenamePreset = FilenamePreset(rawValue: defaults.string(forKey: "filenamePreset") ?? "") ?? .nameDateTime
        let storedTags = (defaults.stringArray(forKey: "filenameCustomTags") ?? []).compactMap { FilenameTag(rawValue: $0) }
        filenameCustomTags = storedTags.isEmpty ? [.dateTime] : storedTags
        filenameSeparator = FilenameSeparator(rawValue: defaults.string(forKey: "filenameSeparator") ?? "") ?? .space
        filenameNextNumber = max(1, defaults.object(forKey: "filenameNextNumber") as? Int ?? 1)
        filenameTemplate = defaults.string(forKey: "filenameTemplate") ?? "Zapp {date} at {time}"
        exportFormat = ExportFormatMode(rawValue: defaults.string(forKey: "exportFormat") ?? "") ?? .auto
        downscaleTo1x = defaults.bool(forKey: "downscaleTo1x")
        preserveSaveAsCase = defaults.object(forKey: "preserveSaveAsCase") as? Bool ?? true
        ocrLanguages = defaults.stringArray(forKey: "ocrLanguages") ?? ["en-US"]
        ocrRemoveLineBreaks = defaults.bool(forKey: "ocrRemoveLineBreaks")
        ocrCleanDoubleSpaces = defaults.object(forKey: "ocrCleanDoubleSpaces") as? Bool ?? true
        recordingFormat = defaults.string(forKey: "recordingFormat") ?? "mp4"
        showSelectionActionBar = defaults.object(forKey: "showSelectionActionBar") as? Bool ?? true
        recordSystemAudio = defaults.object(forKey: "recordSystemAudio") as? Bool ?? true
        recordMicrophone = defaults.object(forKey: "recordMicrophone") as? Bool ?? true
        recordCountdownEnabled = defaults.object(forKey: "recordCountdownEnabled") as? Bool ?? true
        recordQuality = defaults.string(forKey: "recordQuality") ?? "best"
        recordClickHighlight = defaults.object(forKey: "recordClickHighlight") as? Bool ?? true
        recordKeystrokeHUD = defaults.object(forKey: "recordKeystrokeHUD") as? Bool ?? false
        recordKeystrokeSize = KeystrokeHUDSize(rawValue: defaults.string(forKey: "recordKeystrokeSize") ?? "") ?? .standard
        recordKeystrokeSound = defaults.object(forKey: "recordKeystrokeSound") as? Bool ?? true
        recordKeystrokeSoundStyle = KeystrokeSoundStyle(rawValue: defaults.string(forKey: "recordKeystrokeSoundStyle") ?? "") ?? .mechanical
        recordWebcamBubble = defaults.object(forKey: "recordWebcamBubble") as? Bool ?? false
        webcamShape = WebcamShape(rawValue: defaults.string(forKey: "webcamShape") ?? "") ?? .squircle
        webcamBorderStyle = WebcamBorderStyle(rawValue: defaults.string(forKey: "webcamBorderStyle") ?? "") ?? .frosted
        webcamBubbleSize = WebcamBubbleSize(rawValue: defaults.string(forKey: "webcamBubbleSize") ?? "") ?? .medium
        webcamCustomExtent = CGFloat(defaults.double(forKey: "webcamCustomExtent"))
        webcamMirrorVideo = defaults.object(forKey: "webcamMirrorVideo") as? Bool ?? true
        webcamDeviceID = defaults.string(forKey: "webcamDeviceID") ?? ""
        showVideoTrimmerAfterRecord = defaults.object(forKey: "showVideoTrimmerAfterRecord") as? Bool ?? true
        clipboardAutoPaste = defaults.object(forKey: "clipboardAutoPaste") as? Bool ?? true
        clipboardIgnoreConcealed = defaults.object(forKey: "clipboardIgnoreConcealed") as? Bool ?? true
        clipboardMaskConcealed = defaults.object(forKey: "clipboardMaskConcealed") as? Bool ?? true
        clipboardMaxCount = defaults.object(forKey: "clipboardMaxCount") as? Int ?? 0
        autoCheckUpdates = defaults.object(forKey: "autoCheckUpdates") as? Bool ?? true

        var map: [HotkeyAction: HotkeyBinding] = [:]
        if let data = defaults.data(forKey: "hotkeyBindings"),
           let decoded = try? JSONDecoder().decode([String: HotkeyBinding].self, from: data) {
            for action in HotkeyAction.allCases {
                map[action] = decoded[action.rawValue] ?? action.defaultBinding
            }
        } else {
            for action in HotkeyAction.allCases {
                map[action] = action.defaultBinding
            }
        }

        // One-time migration: Quick Record moved from⌃⇧R to ⌘⇧R so it reads as "record".
        // Only migrate when the stored value is still the untouched previous default, so a
        // shortcut the user customized for themselves is never overwritten.
        let previousQuickRecord = HotkeyBinding(keyCode: UInt32(kVK_ANSI_R),
                                                modifiers: UInt32(controlKey | shiftKey),
                                                isEnabled: true)
        if map[.quickRecord] == previousQuickRecord {
            map[.quickRecord] = HotkeyBinding(keyCode: UInt32(kVK_ANSI_R),
                                              modifiers: UInt32(cmdKey | shiftKey),
                                              isEnabled: true)
        }
        hotkeyBindings = map

        if let rectStr = defaults.string(forKey: "lastAreaRect") {
            let r = NSRectFromString(rectStr)
            if r.width > 1 && r.height > 1 {
                lastAreaRect = r
            }
        }

        // Sync Launch at Login with both SMAppService and User LaunchAgent (self-healing if previously enabled).
        let storedLoginPref = defaults.object(forKey: "launchAtLogin") as? Bool
        if storedLoginPref == true {
            updateLoginItem(enabled: true)
            launchAtLogin = isLaunchAtLoginActive() || true
        } else {
            launchAtLogin = isLaunchAtLoginActive()
        }
    }

    func binding(for action: HotkeyAction) -> HotkeyBinding {
        hotkeyBindings[action] ?? action.defaultBinding
    }

    func setBinding(_ binding: HotkeyBinding, for action: HotkeyAction) {
        hotkeyBindings[action] = binding
    }

    private var launchAgentPlistURL: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return lib
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("com.opensource.zapp.plist")
    }

    func isLaunchAtLoginActive() -> Bool {
        SMAppService.mainApp.status == .enabled || FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
    }

    private func preferredLaunchAppPath() -> String {
        let currentPath = Bundle.main.bundleURL.standardizedFileURL.path
        let appsCopy = "/Applications/Zapp.app"
        if currentPath.hasPrefix("/Volumes/") || currentPath.contains("/DerivedData/") {
            if FileManager.default.fileExists(atPath: appsCopy) {
                return appsCopy
            }
        }
        if currentPath.hasSuffix(".app") {
            return currentPath
        }
        return appsCopy
    }

    private func updateLoginItem(enabled: Bool) {
        if enabled {
            try? SMAppService.mainApp.register()
            if SMAppService.mainApp.status != .enabled {
                installLaunchAgentPlist(appPath: preferredLaunchAppPath())
            } else {
                removeLaunchAgentPlist()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try? SMAppService.mainApp.unregister()
            }
            removeLaunchAgentPlist()
        }
    }

    private func installLaunchAgentPlist(appPath: String) {
        let plistURL = launchAgentPlistURL
        let dir = plistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "Label": "com.opensource.zapp",
            "ProgramArguments": ["/usr/bin/open", "-g", appPath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0) {
            try? data.write(to: plistURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)
        }
    }

    private func removeLaunchAgentPlist() {
        let plistURL = launchAgentPlistURL
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["bootout", "gui/\(getuid())/com.opensource.zapp"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(at: plistURL)
    }

    // MARK: - Save Folder Security-Scoped Bookmark

    func defaultSaveFolderURL() -> URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    func setSaveFolderURL(_ url: URL) throws {
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(bookmark, forKey: "saveFolderBookmark")
        defaults.set(url.path, forKey: "saveFolderPathDisplay")
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        _ = url.startAccessingSecurityScopedResource()
        activeSecurityScopedURL = url
    }

    func resolveSaveFolderURL() -> URL {
        if let data = defaults.data(forKey: "saveFolderBookmark") {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                if stale {
                    try? setSaveFolderURL(url)
                }
                if activeSecurityScopedURL != url {
                    activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
                    _ = url.startAccessingSecurityScopedResource()
                    activeSecurityScopedURL = url
                }
                return url
            }
        }
        return defaultSaveFolderURL()
    }

    var saveFolderDisplayPath: String {
        defaults.string(forKey: "saveFolderPathDisplay") ?? resolveSaveFolderURL().path
    }
}

extension Notification.Name {
    static let zappSettingsChanged = Notification.Name("com.opensource.zapp.settingsChanged")
    static let zappHotkeysChanged = Notification.Name("com.opensource.zapp.hotkeysChanged")
    static let zappExecuteAction = Notification.Name("com.opensource.zapp.executeAction")
    static let zappUpdateStateChanged = Notification.Name("com.opensource.zapp.updateStateChanged")
    static let zappPrepareForUpdateRelaunch = Notification.Name("com.opensource.zapp.prepareForUpdateRelaunch")
}
