import Cocoa
import SwiftUI

struct CaptureHistoryItem: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let sourceAppName: String
    let width: Int
    let height: Int
    let imageFilename: String
    var ocrText: String
}

@MainActor
final class PersistentHistoryStore: ObservableObject {
    static let shared = PersistentHistoryStore()

    @Published private(set) var items: [CaptureHistoryItem] = []

    private let baseDir: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let rootDir = appSupport.appendingPathComponent("Zapp", isDirectory: true)
        let dir = rootDir.appendingPathComponent("History", isDirectory: true)
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true, attributes: attrs)
        try? FileManager.default.setAttributes(attrs, ofItemAtPath: rootDir.path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: attrs)
        try? FileManager.default.setAttributes(attrs, ofItemAtPath: dir.path)
        return dir
    }()

    private var indexURL: URL { baseDir.appendingPathComponent("index.json") }

    private init() {
        load()
    }

    func imageURL(for item: CaptureHistoryItem) -> URL {
        baseDir.appendingPathComponent(item.imageFilename)
    }

    func loadCGImage(for item: CaptureHistoryItem) -> CGImage? {
        guard let data = try? Data(contentsOf: imageURL(for: item)) else { return nil }
        return ExportManager.decodeCGImage(fromData: data)
    }

    func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([CaptureHistoryItem].self, from: data) else {
            items = []
            return
        }
        items = decoded.filter { FileManager.default.fileExists(atPath: imageURL(for: $0).path) }
    }

    func recordCapture(id: UUID = UUID(), cgImage: CGImage, sourceAppName: String) {
        let filename = "\(id.uuidString).png"
        let fileURL = baseDir.appendingPathComponent(filename)
        guard let encoded = try? ExportManager.encode(cgImage: cgImage, mode: .png) else { return }
        try? encoded.data.write(to: fileURL, options: .atomic)

        if let existingIdx = items.firstIndex(where: { $0.id == id }) {
            items[existingIdx].ocrText = items[existingIdx].ocrText
        } else {
            let entry = CaptureHistoryItem(
                id: id,
                date: Date(),
                sourceAppName: sourceAppName,
                width: cgImage.width,
                height: cgImage.height,
                imageFilename: filename,
                ocrText: ""
            )
            items.insert(entry, at: 0)
            if items.count > 80 {
                let overflow = Array(items.dropFirst(80))
                items = Array(items.prefix(80))
                for old in overflow {
                    try? FileManager.default.removeItem(at: imageURL(for: old))
                }
            }
        }
        persist()

        // Background Vision OCR indexing for instant screenshot text search
        let targetID = id
        Task.detached(priority: .utility) {
            guard let res = try? await VisionEngine.recognizeTextAndBarcodes(in: cgImage) else { return }
            let combinedText = ([res.formattedText] + res.qrPayloads).filter { !$0.isEmpty }.joined(separator: " ")
            await MainActor.run {
                if let idx = PersistentHistoryStore.shared.items.firstIndex(where: { $0.id == targetID }) {
                    PersistentHistoryStore.shared.items[idx].ocrText = combinedText
                    PersistentHistoryStore.shared.persist()
                }
            }
        }
    }

    func deleteItem(id: UUID) {
        if let item = items.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: imageURL(for: item))
        }
        items.removeAll { $0.id == id }
        persist()
    }

    func clearAll() {
        for item in items {
            try? FileManager.default.removeItem(at: imageURL(for: item))
        }
        items.removeAll()
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

final class HistoryLibraryWindowController: NSWindowController {
    static let shared = HistoryLibraryWindowController()

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Capture Library & OCR Search"
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 640, height: 420)
        win.center()
        win.contentViewController = NSHostingController(rootView: HistoryLibraryView())
        super.init(window: win)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        window?.center()
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct HistoryLibraryView: View {
    @ObservedObject private var store = PersistentHistoryStore.shared
    @State private var query: String = ""
    @State private var selectedIDs: [UUID] = []
    @State private var combineSideBySide = true
    @State private var addBeforeAfterLabels = true

    private var filtered: [CaptureHistoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.items }
        return store.items.filter {
            $0.sourceAppName.lowercased().contains(q) ||
            $0.ocrText.lowercased().contains(q)
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 14)
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Search & Combine Bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("Search screenshots by recognized OCR text or app name…", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Divider().frame(height: 18)

                if selectedIDs.count >= 2 {
                    Toggle("Side-by-Side", isOn: $combineSideBySide)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .fixedSize()
                    if selectedIDs.count == 2 {
                        Toggle("Before/After", isOn: $addBeforeAfterLabels)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                            .fixedSize()
                    }
                    Button("Combine (\(selectedIDs.count))") {
                        combineSelected()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                }

                Button("Clear All") {
                    selectedIDs.removeAll()
                    store.clearAll()
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(store.items.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.stack")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text(store.items.isEmpty ? "No Captures Saved Yet" : "No Matching Captures Found")
                        .font(.headline)
                    Text(store.items.isEmpty
                         ? "Screenshots you take appear here automatically and are indexed with Apple Vision OCR."
                         : "Try a different OCR keyword or clear the search filter.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(filtered) { item in
                            HistoryCardView(
                                item: item,
                                imageURL: store.imageURL(for: item),
                                isSelected: selectedIDs.contains(item.id),
                                selectionOrder: selectedIDs.firstIndex(of: item.id).map { $0 + 1 },
                                onToggleSelect: { toggleSelection(item.id) },
                                onEdit: { openInEditor(item) },
                                onCopy: { copyItem(item) },
                                onPin: { pinItem(item) },
                                onDelete: {
                                    selectedIDs.removeAll { $0 == item.id }
                                    store.deleteItem(id: item.id)
                                }
                            )
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(minWidth: 680, idealWidth: 820, minHeight: 420, idealHeight: 560)
    }

    private func toggleSelection(_ id: UUID) {
        if let idx = selectedIDs.firstIndex(of: id) {
            selectedIDs.remove(at: idx)
        } else {
            selectedIDs.append(id)
        }
    }

    private func openInEditor(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        CaptureEngine.shared.openImageInEditor(cg, sourceAppName: item.sourceAppName)
    }

    private func copyItem(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        ExportManager.copyToClipboard(cgImage: cg)
        ToastHUD.shared.show(message: "Copied to Clipboard")
    }

    private func pinItem(_ item: CaptureHistoryItem) {
        guard let cg = store.loadCGImage(for: item) else { return }
        let pin = PinnedWindowController(cgImage: cg)
        pin.show()
    }

    private func combineSelected() {
        let images = selectedIDs.compactMap { id in
            store.items.first(where: { $0.id == id }).flatMap { store.loadCGImage(for: $0) }
        }
        guard images.count >= 2,
              let combined = BackdropRenderer.combineImages(
                images,
                sideBySide: combineSideBySide,
                addBeforeAfterLabels: addBeforeAfterLabels
              ) else { return }
        selectedIDs.removeAll()
        CaptureEngine.shared.presentCapturedImage(combined, sourceAppName: "Combined")
    }
}

private struct HistoryCardView: View {
    let item: CaptureHistoryItem
    let imageURL: URL
    let isSelected: Bool
    let selectionOrder: Int?
    let onToggleSelect: () -> Void
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onPin: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Color.black.opacity(0.25)
                    }
                }
                .frame(height: 128)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.25))
                .cornerRadius(8)
                .onTapGesture(count: 2) { onEdit() }

                Button(action: onToggleSelect) {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.black.opacity(0.55))
                            .frame(width: 22, height: 22)
                        if let selectionOrder {
                            Text("\(selectionOrder)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                        } else {
                            Circle()
                                .stroke(Color.white.opacity(0.65), lineWidth: 1.5)
                                .frame(width: 16, height: 16)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(6)
            }

            HStack {
                Text("\(item.width)×\(item.height) • \(item.sourceAppName)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(item.date, style: .time)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Text(item.ocrText.isEmpty ? "No text recognized" : item.ocrText.replacingOccurrences(of: "\n", with: " "))
                .font(.caption2)
                .foregroundColor(item.ocrText.isEmpty ? .secondary.opacity(0.45) : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            HStack(spacing: 6) {
                Button("Edit", action: onEdit).controlSize(.mini).buttonStyle(.borderedProminent)
                Button("Copy", action: onCopy).controlSize(.mini).buttonStyle(.bordered)
                Button("Pin", action: onPin).controlSize(.mini).buttonStyle(.bordered)
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .controlSize(.mini)
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(isSelected ? 0.09 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? Color.accentColor : Color.white.opacity(0.1), lineWidth: isSelected ? 2 : 1)
        )
        .onAppear {
            if thumbnail == nil {
                thumbnail = NSImage(contentsOf: imageURL)
            }
        }
    }
}
