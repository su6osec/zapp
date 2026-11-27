import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit
import Carbon.HIToolbox

enum ClipboardItemKind: String, Codable, CaseIterable {
    case text
    case image
    case file

    var label: String {
        switch self {
        case .text: return "Text"
        case .image: return "Image"
        case .file: return "Doc"
        }
    }

    var symbolName: String {
        switch self {
        case .text: return "doc.text"
        case .image: return "photo"
        case .file: return "doc.fill"
        }
    }
}

enum ClipboardFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case text = "Text"
    case image = "Images"
    case file = "Docs"
    case pinned = "Pinned"

    var id: String { rawValue }
}

struct ClipboardHistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    var date: Date
    var kind: ClipboardItemKind
    var textContent: String?
    var rtfFilename: String?
    var imageFilename: String?
    var imageDigest: String?
    var imageWidth: Int?
    var imageHeight: Int?
    var filePaths: [String]?
    var sourceAppName: String
    var isPinned: Bool = false
    var isConcealed: Bool? = nil

    var concealedFlag: Bool { isConcealed ?? false }

    var displayTitle: String {
        switch kind {
        case .text:
            if concealedFlag && AppSettings.shared.clipboardMaskConcealed {
                return "•••••••• (Sensitive)"
            }
            let trimmed = (textContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let collapsed = trimmed.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            return collapsed.isEmpty ? "(Whitespace)" : String(collapsed.prefix(160))
        case .image:
            let w = imageWidth ?? 0
            let h = imageHeight ?? 0
            if let first = filePaths?.first {
                let name = URL(fileURLWithPath: first).lastPathComponent
                let extra = (filePaths?.count ?? 0) > 1 ? " (+\((filePaths?.count ?? 1) - 1))" : ""
                return w > 0 && h > 0 ? "\(name)\(extra) • \(w) × \(h)" : "\(name)\(extra)"
            }
            return "Image • \(w) × \(h) px"
        case .file:
            let urls = (filePaths ?? []).map { URL(fileURLWithPath: $0) }
            if urls.count == 1, let first = urls.first {
                return first.lastPathComponent
            }
            if let first = urls.first {
                return "\(first.lastPathComponent) (+\(urls.count - 1) more)"
            }
            return "Document"
        }
    }

    var previewHelpText: String {
        if concealedFlag && AppSettings.shared.clipboardMaskConcealed {
            return "Sensitive clip from \(sourceAppName) • Click to paste"
        }
        if kind == .text, let txt = textContent, !txt.isEmpty {
            let trimmed = txt.trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = trimmed.count > 600 ? String(trimmed.prefix(600)) + "…" : trimmed
            return "Click / ↩ to paste • ⌥Click / ⌥↩: Plain Text\n\n\(snippet)"
        }
        return "Click / ↩ to paste"
    }

    var webURL: URL? {
        guard kind == .text else { return nil }
        let trimmed = (textContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n"),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    var contentHash: String {
        switch kind {
        case .text:
            return "T:\(textContent ?? "")"
        case .file:
            return "F:\((filePaths ?? []).joined(separator: "|"))"
        case .image:
            if let digest = imageDigest {
                return "I:\(digest)"
            }
            return "I:\(imageWidth ?? 0)x\(imageHeight ?? 0):\(sourceAppName)"
        }
    }
}

@MainActor
final class ClipboardHistoryStore: ObservableObject {
    static let shared = ClipboardHistoryStore()

    @Published private(set) var entries: [ClipboardHistoryEntry] = []

    private var timer: Timer?
    private var lastObservedChangeCount: Int = NSPasteboard.general.changeCount
    private var suppressNextChangeCount: Int = -1
    private var settingsObserver: NSObjectProtocol?

    private let baseDir: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let rootDir = appSupport.appendingPathComponent("Zapp", isDirectory: true)
        let dir = rootDir.appendingPathComponent("ClipboardHistory", isDirectory: true)
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true, attributes: attrs)
        try? FileManager.default.setAttributes(attrs, ofItemAtPath: rootDir.path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: attrs)
        try? FileManager.default.setAttributes(attrs, ofItemAtPath: dir.path)
        return dir
    }()

    private var blobsDir: URL {
        let d = baseDir.appendingPathComponent("blobs", isDirectory: true)
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: attrs)
        try? FileManager.default.setAttributes(attrs, ofItemAtPath: d.path)
        return d
    }

    private var indexURL: URL { baseDir.appendingPathComponent("clipboard_index.json") }

    private init() {
        load()
    }

    func startMonitoring() {
        timer?.invalidate()
        lastObservedChangeCount = NSPasteboard.general.changeCount
        if AppSettings.shared.hasCompletedOnboarding && entries.isEmpty {
            captureCurrentPasteboard(NSPasteboard.general)
        }
        if settingsObserver == nil {
            settingsObserver = NotificationCenter.default.addObserver(
                forName: .zappSettingsChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if AppSettings.shared.hasCompletedOnboarding && self.entries.isEmpty {
                        self.captureCurrentPasteboard(NSPasteboard.general)
                    }
                    self.trimToMaxCount()
                    self.persist()
                }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollPasteboard()
            }
        }
    }

    func blobURL(for filename: String) -> URL {
        blobsDir.appendingPathComponent(filename)
    }

    func loadCGImage(for entry: ClipboardHistoryEntry) -> CGImage? {
        if let fn = entry.imageFilename,
           let data = try? Data(contentsOf: blobURL(for: fn)),
           let cg = ExportManager.decodeCGImage(fromData: data) {
            return cg
        }
        if let first = entry.filePaths?.first,
           Self.isImageFilePath(first),
           let data = try? Data(contentsOf: URL(fileURLWithPath: first)) {
            return ExportManager.decodeCGImage(fromData: data)
        }
        return nil
    }

    private static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "svg", "avif"
    ]

    static func isImageFileURL(_ url: URL) -> Bool {
        isImageFilePath(url.path)
    }

    static func isImageFilePath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if imageFileExtensions.contains(ext) { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ClipboardHistoryEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded.map { entry in
            var copy = entry
            if copy.kind == .file,
               let paths = copy.filePaths, !paths.isEmpty,
               paths.allSatisfy({ Self.isImageFilePath($0) }) {
                copy.kind = .image
            }
            return copy
        }
    }

    private func persist() {
        let snapshot = entries
        let url = indexURL
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func pollPasteboard() {
        guard AppSettings.shared.hasCompletedOnboarding else { return }
        let pb = NSPasteboard.general
        let cc = pb.changeCount
        guard cc != lastObservedChangeCount else { return }
        lastObservedChangeCount = cc
        if cc == suppressNextChangeCount {
            return
        }
        captureCurrentPasteboard(pb)
    }

    private func captureCurrentPasteboard(_ pb: NSPasteboard) {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceApp = frontApp?.localizedName ?? "System"
        let sourceBundleID = frontApp?.bundleIdentifier?.lowercased() ?? ""

        let concealedPasteboardTypes: Set<String> = [
            "org.nspasteboard.transienttype",
            "org.nspasteboard.concealedtype",
            "org.nspasteboard.autogeneratedtype",
            "com.agilebits.onepassword"
        ]
        let pbTypes = (pb.types ?? []).map { $0.rawValue.lowercased() }
        let hasConcealedType = pbTypes.contains { concealedPasteboardTypes.contains($0) }
        let passwordBundleHints = [
            "com.apple.passwords",
            "1password",
            "agilebits",
            "bitwarden",
            "lastpass",
            "dashlane",
            "keepass",
            "enpass",
            "keepersecurity"
        ]
        let isPasswordManagerApp = passwordBundleHints.contains { sourceBundleID.contains($0) }
        let isConcealedCopy = hasConcealedType || isPasswordManagerApp

        if isConcealedCopy && AppSettings.shared.clipboardIgnoreConcealed {
            return
        }

        // 1. Copied files / PDFs / documents / folders (public.file-url)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.map(\.path)
            let allImages = urls.allSatisfy { Self.isImageFileURL($0) }

            if allImages {
                let firstURL = urls[0]
                let cg: CGImage? = (urls.count == 1)
                    ? ((try? Data(contentsOf: firstURL)).flatMap { ExportManager.decodeCGImage(fromData: $0) }
                       ?? ExportManager.imageFromClipboard())
                    : nil
                let encoded = cg.flatMap { try? ExportManager.encode(cgImage: $0, mode: .png) }
                let digest = encoded.map { SHA256.hash(data: $0.data).map { String(format: "%02x", $0) }.joined() }

                if let idx = entries.firstIndex(where: {
                    ($0.kind == .image && digest != nil && $0.imageDigest == digest) ||
                    ($0.filePaths == paths && $0.kind == .image)
                }) {
                    var moved = entries.remove(at: idx)
                    moved.date = Date()
                    moved.sourceAppName = sourceApp
                    if isConcealedCopy { moved.isConcealed = true }
                    insertRespectingPins(moved)
                    persist()
                    return
                }

                let id = UUID()
                var fn: String? = nil
                if let encoded {
                    let name = "\(id.uuidString).png"
                    try? encoded.data.write(to: blobURL(for: name), options: .atomic)
                    fn = name
                }
                let entry = ClipboardHistoryEntry(
                    id: id,
                    date: Date(),
                    kind: .image,
                    imageFilename: fn,
                    imageDigest: digest,
                    imageWidth: cg?.width,
                    imageHeight: cg?.height,
                    filePaths: paths,
                    sourceAppName: sourceApp,
                    isConcealed: isConcealedCopy ? true : nil
                )
                insertRespectingPins(entry)
                persist()
                return
            }

            let hash = "F:\(paths.joined(separator: "|"))"
            if let idx = entries.firstIndex(where: { $0.contentHash == hash }) {
                var moved = entries.remove(at: idx)
                moved.date = Date()
                moved.sourceAppName = sourceApp
                if isConcealedCopy { moved.isConcealed = true }
                insertRespectingPins(moved)
                persist()
                return
            }
            let entry = ClipboardHistoryEntry(
                id: UUID(),
                date: Date(),
                kind: .file,
                filePaths: paths,
                sourceAppName: sourceApp
            )
            insertRespectingPins(entry)
            persist()
            return
        }

        // 2. Copied image data (excluding Finder icon payloads handled above)
        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType(UTType.gif.identifier)
        ]
        var hasImagePayload = false
        for t in imageTypes {
            if pb.data(forType: t) != nil {
                hasImagePayload = true
                break
            }
        }
        if hasImagePayload, let cg = ExportManager.imageFromClipboard(),
           let encoded = try? ExportManager.encode(cgImage: cg, mode: .png) {
            let digest = SHA256.hash(data: encoded.data).map { String(format: "%02x", $0) }.joined()
            if let idx = entries.firstIndex(where: { $0.kind == .image && $0.imageDigest == digest }) {
                var moved = entries.remove(at: idx)
                moved.date = Date()
                moved.sourceAppName = sourceApp
                insertRespectingPins(moved)
                persist()
                return
            }
            let id = UUID()
            let fn = "\(id.uuidString).png"
            try? encoded.data.write(to: blobURL(for: fn), options: .atomic)

            let entry = ClipboardHistoryEntry(
                id: id,
                date: Date(),
                kind: .image,
                imageFilename: fn,
                imageDigest: digest,
                imageWidth: cg.width,
                imageHeight: cg.height,
                sourceAppName: sourceApp
            )
            insertRespectingPins(entry)
            persist()
            return
        }

        // 3. Copied text / links / code / RTF
        if let str = pb.string(forType: .string), !str.isEmpty {
            let hash = "T:\(str)"
            if let idx = entries.firstIndex(where: { $0.contentHash == hash }) {
                var moved = entries.remove(at: idx)
                moved.date = Date()
                moved.sourceAppName = sourceApp
                if isConcealedCopy { moved.isConcealed = true }
                insertRespectingPins(moved)
                persist()
                return
            }
            let id = UUID()
            var rtfFn: String?
            if let rtfData = pb.data(forType: .rtf), !rtfData.isEmpty {
                let name = "\(id.uuidString).rtf"
                try? rtfData.write(to: blobURL(for: name), options: .atomic)
                rtfFn = name
            }
            let entry = ClipboardHistoryEntry(
                id: id,
                date: Date(),
                kind: .text,
                textContent: str,
                rtfFilename: rtfFn,
                sourceAppName: sourceApp,
                isConcealed: isConcealedCopy ? true : nil
            )
            insertRespectingPins(entry)
            persist()
        }
    }

    private func insertRespectingPins(_ entry: ClipboardHistoryEntry) {
        if entry.isPinned {
            entries.insert(entry, at: 0)
        } else {
            let firstUnpinned = entries.firstIndex(where: { !$0.isPinned }) ?? entries.count
            entries.insert(entry, at: firstUnpinned)
        }
        trimToMaxCount()
    }

    private func trimToMaxCount() {
        let limit = AppSettings.shared.clipboardMaxCount
        guard limit > 0, entries.count > limit else { return }
        while entries.count > limit, let dropIdx = entries.lastIndex(where: { !$0.isPinned }) {
            let dropped = entries.remove(at: dropIdx)
            if let fn = dropped.imageFilename { try? FileManager.default.removeItem(at: blobURL(for: fn)) }
            if let rtf = dropped.rtfFilename { try? FileManager.default.removeItem(at: blobURL(for: rtf)) }
        }
    }

    func togglePin(id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        var item = entries.remove(at: idx)
        item.isPinned.toggle()
        insertRespectingPins(item)
        persist()
    }

    func deleteEntry(id: UUID) {
        if let entry = entries.first(where: { $0.id == id }) {
            if let fn = entry.imageFilename { try? FileManager.default.removeItem(at: blobURL(for: fn)) }
            if let rtf = entry.rtfFilename { try? FileManager.default.removeItem(at: blobURL(for: rtf)) }
        }
        entries.removeAll { $0.id == id }
        persist()
    }

    func clearUnpinned() {
        for entry in entries where !entry.isPinned {
            if let fn = entry.imageFilename { try? FileManager.default.removeItem(at: blobURL(for: fn)) }
            if let rtf = entry.rtfFilename { try? FileManager.default.removeItem(at: blobURL(for: rtf)) }
        }
        entries.removeAll { !$0.isPinned }
        persist()
    }

    func restoreToClipboard(_ entry: ClipboardHistoryEntry, plainText: Bool = false) {
        let pb = NSPasteboard.general
        switch entry.kind {
        case .text:
            pb.clearContents()
            let item = NSPasteboardItem()
            if !plainText, let rtfFn = entry.rtfFilename, let rtfData = try? Data(contentsOf: blobURL(for: rtfFn)) {
                item.setData(rtfData, forType: .rtf)
            }
            if let str = entry.textContent {
                item.setString(str, forType: .string)
            }
            pb.writeObjects([item])
        case .image:
            let existingURLs = (entry.filePaths ?? [])
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) as NSURL }
            if !existingURLs.isEmpty {
                pb.clearContents()
                pb.writeObjects(existingURLs)
            } else if let cg = loadCGImage(for: entry) {
                ExportManager.copyToClipboard(cgImage: cg)
            }
        case .file:
            let urls = (entry.filePaths ?? []).map { URL(fileURLWithPath: $0) as NSURL }
            guard !urls.isEmpty else { return }
            pb.clearContents()
            pb.writeObjects(urls)
        }
        suppressNextChangeCount = pb.changeCount
        NotificationCenter.default.post(name: .zappExecuteAction, object: "flashCheckmark")
        if plainText {
            ToastHUD.shared.show(message: "Copied as Plain Text", symbol: "doc.plaintext")
        } else if !AppSettings.shared.clipboardAutoPaste {
            ToastHUD.shared.show(message: "Copied Clip to Clipboard", symbol: "doc.on.clipboard")
        }
    }
}

private final class CopyClipKeySelection: ObservableObject {
    @Published var selectedIndex: Int = 0
    @Published var filteredEntries: [ClipboardHistoryEntry] = []
    var onCommitSelection: ((ClipboardHistoryEntry, Bool) -> Void)?

    func moveSelection(by delta: Int) {
        guard !filteredEntries.isEmpty else { return }
        let next = max(0, min(filteredEntries.count - 1, selectedIndex + delta))
        selectedIndex = next
    }

    func commitCurrent(plainText: Bool) {
        guard !filteredEntries.isEmpty else { return }
        let idx = max(0, min(filteredEntries.count - 1, selectedIndex))
        onCommitSelection?(filteredEntries[idx], plainText)
    }

    func commitQuickSlot(_ oneBasedSlot: Int, plainText: Bool) {
        let idx = oneBasedSlot - 1
        guard idx >= 0 && idx < filteredEntries.count else { return }
        onCommitSelection?(filteredEntries[idx], plainText)
    }
}

private final class CopyClipPanel: NSPanel {
    var onEsc: (() -> Void)?
    var onMoveSelection: ((Int) -> Void)?
    var onPasteSelected: ((Bool) -> Void)?
    var onQuickSlot: ((Int, Bool) -> Void)?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEsc?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let plainText = flags.contains(.option)

            switch event.keyCode {
            case 53: // Esc
                onEsc?()
                return
            case 125: // Down Arrow
                onMoveSelection?(1)
                return
            case 126: // Up Arrow
                onMoveSelection?(-1)
                return
            case 36, 76: // Return / Enter
                onPasteSelected?(plainText)
                return
            default:
                if flags.contains(.command),
                   let chars = event.charactersIgnoringModifiers,
                   let slot = Int(chars), (1...9).contains(slot) {
                    onQuickSlot?(slot, plainText)
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

private struct CopyClipGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .hudWindow
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

final class ClipboardManagerWindowController: NSWindowController {
    static let shared = ClipboardManagerWindowController()

    private let selection = CopyClipKeySelection()
    private var previousApplication: NSRunningApplication?

    private init() {
        let panel = CopyClipPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 540),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Clipboard Clips"
        panel.titlebarAppearsTransparent = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 370, height: 390)
        panel.maxSize = NSSize(width: 660, height: 900)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        super.init(window: panel)

        selection.onCommitSelection = { [weak self] entry, plainText in
            self?.commitSelection(entry, plainText: plainText)
        }
        panel.onEsc = { [weak self] in
            self?.dismissAndRestoreFocus()
        }
        panel.onMoveSelection = { [weak selection] delta in
            selection?.moveSelection(by: delta)
        }
        panel.onPasteSelected = { [weak selection] plainText in
            selection?.commitCurrent(plainText: plainText)
        }
        panel.onQuickSlot = { [weak selection] slot, plainText in
            selection?.commitQuickSlot(slot, plainText: plainText)
        }

        panel.contentViewController = NSHostingController(
            rootView: CopyClipListView(selection: selection) { [weak self] entry, plainText in
                self?.commitSelection(entry, plainText: plainText)
            }
        )
        centerOnScreen()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        if let win = window, win.isVisible && win.isKeyWindow {
            dismissAndRestoreFocus()
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApplication = front
        }
        selection.selectedIndex = 0
        centerOnScreen()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func dismissAndRestoreFocus() {
        window?.close()
        let prev = previousApplication
        previousApplication = nil
        prev?.activate()
    }

    private func commitSelection(_ entry: ClipboardHistoryEntry, plainText: Bool) {
        ClipboardHistoryStore.shared.restoreToClipboard(entry, plainText: plainText)
        window?.close()
        let targetApp = previousApplication
        previousApplication = nil

        guard AppSettings.shared.clipboardAutoPaste, let targetApp else { return }
        targetApp.activate()

        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() else {
            ToastHUD.shared.show(
                message: "Copied Clip to Clipboard",
                symbol: "doc.on.clipboard",
                subtitle: "Enable Accessibility to auto-paste"
            )
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            Self.sendCommandV()
        }
    }

    private static func sendCommandV() {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let vKey = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func centerOnScreen() {
        guard let window else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else {
            window.center()
            return
        }
        let sz = window.frame.size
        window.setFrameOrigin(NSPoint(x: round(vf.midX - sz.width / 2), y: round(vf.midY - sz.height / 2)))
    }
}

private struct CopyClipListView: View {
    @ObservedObject var selection: CopyClipKeySelection
    let onCommit: (ClipboardHistoryEntry, Bool) -> Void
    @ObservedObject private var store = ClipboardHistoryStore.shared
    @State private var searchText: String = ""
    @State private var filter: ClipboardFilter = .all

    private var filtered: [ClipboardHistoryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let maskConcealed = AppSettings.shared.clipboardMaskConcealed
        return store.entries.filter { entry in
            switch filter {
            case .all: break
            case .text: if entry.kind != .text { return false }
            case .image: if entry.kind != .image { return false }
            case .file: if entry.kind != .file { return false }
            case .pinned: if !entry.isPinned { return false }
            }
            if q.isEmpty { return true }
            if entry.sourceAppName.lowercased().contains(q) { return true }
            if !(entry.concealedFlag && maskConcealed),
               let txt = entry.textContent?.lowercased(), txt.contains(q) {
                return true
            }
            if let paths = entry.filePaths, paths.contains(where: { $0.lowercased().contains(q) }) { return true }
            return entry.displayTitle.lowercased().contains(q)
        }
    }

    private func syncSelectionList() {
        let current = filtered
        selection.filteredEntries = current
        if selection.selectedIndex >= current.count {
            selection.selectedIndex = max(0, current.count - 1)
        }
    }

    private func count(for filter: ClipboardFilter) -> Int {
        switch filter {
        case .all: return store.entries.count
        case .text: return store.entries.filter { $0.kind == .text }.count
        case .image: return store.entries.filter { $0.kind == .image }.count
        case .file: return store.entries.filter { $0.kind == .file }.count
        case .pinned: return store.entries.filter { $0.isPinned }.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact Search & Filter Header
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Search text, links, images, docs…", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                )
                .cornerRadius(8)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ClipboardFilter.allCases) { f in
                            let selected = (filter == f)
                            Button {
                                filter = f
                            } label: {
                                HStack(spacing: 4) {
                                    Text(f.rawValue)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    Text("\(count(for: f))")
                                        .font(.system(size: 10).monospacedDigit())
                                        .opacity(selected ? 0.9 : 0.65)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(selected ? Color.accentColor : Color.primary.opacity(0.07))
                                .foregroundColor(selected ? .white : .primary)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(selected ? Color.clear : Color.primary.opacity(0.10), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(store.entries.isEmpty ? "No Clips Yet" : "No Matching Clips")
                        .font(.headline)
                    Text("Copy any text, link, image, PDF, or file anywhere on macOS. Click or press ↩ to paste instantly.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, entry in
                                    CopyClipRowView(
                                        entry: entry,
                                        store: store,
                                        quickSlotNumber: idx < 9 ? idx + 1 : nil,
                                        isSelected: idx == selection.selectedIndex,
                                        relativeTimeText: Self.minuteAgoText(from: entry.date, now: context.date),
                                        onSelectToCopy: { plainText in
                                            selection.selectedIndex = idx
                                            onCommit(entry, plainText)
                                        }
                                    )
                                    .id(entry.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                        }
                        .onChange(of: selection.selectedIndex) {
                            let current = filtered
                            guard selection.selectedIndex >= 0 && selection.selectedIndex < current.count else { return }
                            scrollProxy.scrollTo(current[selection.selectedIndex].id, anchor: .center)
                        }
                    }
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)

            // Compact CopyClip Footer
            HStack(spacing: 8) {
                Text("↩ Paste • ⌥↩ Plain • ⌘1-9")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                Spacer()

                Text("\(filtered.count) clips")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)
                    .fixedSize()

                Button("Clear Unpinned") {
                    store.clearUnpinned()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .fixedSize()
                .disabled(store.entries.allSatisfy(\.isPinned))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 370, idealWidth: 420, minHeight: 390, idealHeight: 540)
        .onAppear { syncSelectionList() }
        .onChange(of: filtered.map(\.id)) { syncSelectionList() }
        .background(
            CopyClipGlassBackground()
                .ignoresSafeArea()
        )
    }

    private static func minuteAgoText(from date: Date, now: Date) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        let minutes = elapsed / 60
        if minutes < 1 { return "Just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}

private struct CopyClipRowView: View {
    let entry: ClipboardHistoryEntry
    let store: ClipboardHistoryStore
    let quickSlotNumber: Int?
    let isSelected: Bool
    let relativeTimeText: String
    let onSelectToCopy: (Bool) -> Void

    @State private var thumb: NSImage?
    @State private var isHovering: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            // Left Thumbnail + Middle Clip Content (single-click pastes; ⌥Click pastes plain text)
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 32, height: 32)
                    if entry.concealedFlag {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.orange)
                    } else if entry.kind == .image, let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    } else if entry.kind == .file, let path = entry.filePaths?.first {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 24, height: 24)
                    } else if entry.webURL != nil {
                        Image(systemName: "globe")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.accentColor)
                    } else {
                        Image(systemName: entry.kind.symbolName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.displayTitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 5) {
                        Text(entry.webURL != nil ? "Link" : entry.kind.label)
                            .fontWeight(.semibold)
                        Text("•")
                        Text(entry.sourceAppName)
                        Text("•")
                        Text(relativeTimeText)
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .help(entry.previewHelpText)
            .onTapGesture {
                let plainText = NSEvent.modifierFlags.contains(.option)
                onSelectToCopy(plainText)
            }

            // Trailing Quick Badge & Micro-Actions (isolated from row click)
            HStack(spacing: 6) {
                if let quickSlotNumber, !isHovering {
                    Text("⌘\(quickSlotNumber)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06))
                        .cornerRadius(4)
                }

                if isHovering {
                    if entry.kind == .text && !entry.concealedFlag {
                        Button {
                            onSelectToCopy(true)
                        } label: {
                            Image(systemName: "doc.plaintext")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Paste as Plain Text (⌥↩)")
                    }
                    if entry.kind == .image {
                        Button {
                            if let cg = store.loadCGImage(for: entry) {
                                CaptureEngine.shared.openImageInEditor(cg, sourceAppName: "Clipboard")
                            }
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Open in Editor")
                    } else if let webURL = entry.webURL {
                        Button {
                            NSWorkspace.shared.open(webURL)
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Open Link")
                    } else if entry.kind == .file, let first = entry.filePaths?.first,
                              FileManager.default.fileExists(atPath: first) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)])
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Reveal in Finder")
                    }
                }

                if isHovering || entry.isPinned {
                    Button {
                        store.togglePin(id: entry.id)
                    } label: {
                        Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 11))
                            .foregroundColor(entry.isPinned ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(entry.isPinned ? "Unpin Clip" : "Pin Clip to Top")
                }

                if isHovering {
                    Button {
                        store.deleteEntry(id: entry.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove Clip")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isHovering
                ? Color.accentColor.opacity(0.18)
                : (isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(
                    isHovering || isSelected ? Color.accentColor.opacity(0.46) : Color.primary.opacity(0.07),
                    lineWidth: 1
                )
        )
        .cornerRadius(9)
        .onHover { hovering in
            isHovering = hovering
        }
        .onAppear {
            if entry.kind == .image, thumb == nil {
                if let fn = entry.imageFilename {
                    thumb = NSImage(contentsOf: store.blobURL(for: fn))
                } else if let first = entry.filePaths?.first, FileManager.default.fileExists(atPath: first) {
                    thumb = NSImage(contentsOfFile: first)
                }
            }
        }
    }
}
