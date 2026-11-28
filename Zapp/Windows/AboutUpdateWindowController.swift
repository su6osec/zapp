import Cocoa
import SwiftUI
@preconcurrency import UserNotifications

struct GitHubReleaseInfo: Equatable {
    let tagName: String
    let version: String
    let title: String
    let notes: String
    let downloadURL: URL?
    let assetName: String?
    let assetSize: Int64
    let releasePageURL: URL
}

enum UpdateStatus: Equatable {
    case idle
    case checking
    case upToDate(Date)
    case available(GitHubReleaseInfo)
    case downloading(progress: Double, release: GitHubReleaseInfo)
    case installing(GitHubReleaseInfo)
    case error(String)
}

@MainActor
final class GitHubUpdateManager: NSObject, ObservableObject {
    static let shared = GitHubUpdateManager()

    static let defaultRepository = "su6osec/zapp"

    @Published private(set) var status: UpdateStatus = .idle

    var repositorySlug: String {
        let fromInfo = (Bundle.main.object(forInfoDictionaryKey: "ZappGitHubRepo") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isValidGitHubSlug(fromInfo) ? fromInfo : Self.defaultRepository
    }

    var repositoryURL: URL {
        URL(string: "https://github.com/\(repositorySlug)")!
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    var availableRelease: GitHubReleaseInfo? {
        switch status {
        case .available(let r), .downloading(_, let r), .installing(let r):
            return r
        default:
            return nil
        }
    }

    private var pollTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var cachedETag: String?
    private var lastNotifiedTag: String?
    private var hasStartedMonitoring = false

    private override init() {
        super.init()
    }

    func startMonitoring() {
        guard !hasStartedMonitoring else { return }
        hasStartedMonitoring = true
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard AppSettings.shared.autoCheckUpdates else { return }
                self?.checkForUpdates(userInitiated: false)
            }
        }

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard AppSettings.shared.autoCheckUpdates else { return }
                    self?.checkForUpdates(userInitiated: false)
                }
            }
        }

        if AppSettings.shared.autoCheckUpdates {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.checkForUpdates(userInitiated: false)
            }
        }
    }

    func resolvedFeedURL() -> URL? {
        if let overrideStr = UserDefaults.standard.string(forKey: "zappUpdateFeedURLOverride")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !overrideStr.isEmpty,
           let url = URL(string: overrideStr),
           let scheme = url.scheme?.lowercased(),
           (scheme == "https" || (scheme == "http" && (url.host == "127.0.0.1" || url.host == "localhost"))) {
            return url
        }
        return URL(string: "https://api.github.com/repos/\(repositorySlug)/releases/latest")
    }

    static func isValidGitHubSlug(_ slug: String) -> Bool {
        let parts = slug.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        return parts.allSatisfy { part in
            !part.isEmpty && String(part).unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        switch status {
        case .downloading, .installing:
            return
        default:
            break
        }

        guard let url = resolvedFeedURL() else {
            return
        }

        if userInitiated || availableRelease == nil {
            status = .checking
            NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Zapp-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if !userInitiated, let cachedETag {
            req.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }

        Task {
            do {
                let apiConfig = URLSessionConfiguration.ephemeral
                apiConfig.urlCache = nil
                let apiSession = URLSession(configuration: apiConfig)
                let (data, response) = try await apiSession.data(for: req)
                apiSession.finishTasksAndInvalidate()
                guard let http = response as? HTTPURLResponse else {
                    throw NSError(domain: "ZappUpdate", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid server response."])
                }

                if http.statusCode == 304 || http.statusCode == 404 {
                    if self.availableRelease == nil {
                        self.status = .upToDate(Date())
                    }
                    NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
                    return
                }

                guard (200...299).contains(http.statusCode) else {
                    throw NSError(domain: "ZappUpdate", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Unable to reach GitHub (HTTP \(http.statusCode))."])
                }

                if let etag = http.value(forHTTPHeaderField: "ETag") {
                    self.cachedETag = etag
                }

                let decoded = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
                if decoded.draft == true {
                    self.status = .upToDate(Date())
                    NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
                    return
                }

                let cleanRemote = Self.normalizeVersion(decoded.tagName)
                guard Self.isVersion(cleanRemote, newerThan: self.currentVersion) else {
                    self.status = .upToDate(Date())
                    NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
                    return
                }

                let chosenAsset = Self.selectMacAsset(from: decoded.assets)
                let downloadURL = chosenAsset.flatMap { URL(string: $0.browserDownloadUrl) }
                let pageURL = URL(string: decoded.htmlUrl) ?? repositoryURL.appendingPathComponent("releases")

                let info = GitHubReleaseInfo(
                    tagName: decoded.tagName,
                    version: cleanRemote,
                    title: decoded.name?.isEmpty == false ? decoded.name! : "Zapp \(decoded.tagName)",
                    notes: decoded.body ?? "",
                    downloadURL: downloadURL,
                    assetName: chosenAsset?.name,
                    assetSize: chosenAsset?.size ?? 0,
                    releasePageURL: pageURL
                )

                self.status = .available(info)
                NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
                self.notifyUpdateAvailableIfNeeded(info)
            } catch {
                if userInitiated {
                    self.status = .error(error.localizedDescription)
                } else if self.availableRelease == nil {
                    self.status = .idle
                }
                NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
            }
        }
    }

    private func notifyUpdateAvailableIfNeeded(_ release: GitHubReleaseInfo) {
        guard AppSettings.shared.isSetupComplete else { return }
        guard lastNotifiedTag != release.tagName else { return }
        lastNotifiedTag = release.tagName

        ToastHUD.shared.show(
            message: "Zapp v\(release.version) Available",
            symbol: "arrow.down.circle.fill",
            subtitle: "Click \"Update available\" in the menu bar to install."
        )

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Zapp Update Available (v\(release.version))"
            content.body = "Click \"Update available\" next to the Zapp menu bar icon to update and restart."
            content.sound = .default
            let req = UNNotificationRequest(identifier: "zapp-update-\(release.tagName)", content: content, trigger: nil)
            center.add(req)
        }
    }

    func downloadAndInstallUpdate() {
        guard let release = availableRelease else { return }
        guard let assetURL = release.downloadURL else {
            NSWorkspace.shared.open(release.releasePageURL)
            return
        }
        guard let scheme = assetURL.scheme?.lowercased(),
              (scheme == "https" || (scheme == "http" && (assetURL.host == "127.0.0.1" || assetURL.host == "localhost"))) else {
            status = .error("Blocked insecure update download URL.")
            NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
            return
        }

        status = .downloading(progress: 0.0, release: release)
        NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
        AboutUpdateWindowController.shared.show()

        Task { [weak self] in
            guard let self else { return }
            do {
                let downloadedURL = try await DownloadProgressClient.download(from: assetURL) { [weak self] frac in
                    Task { @MainActor [weak self] in
                        self?.status = .downloading(progress: frac, release: release)
                    }
                }
                self.status = .installing(release)
                NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
                try await Task.detached(priority: .userInitiated) {
                    try Self.stageAndLaunchUpdater(
                        downloadedArchiveURL: downloadedURL,
                        suggestedName: release.assetName ?? assetURL.lastPathComponent,
                        targetBundlePath: Bundle.main.bundleURL.path,
                        expectedBundleID: Bundle.main.bundleIdentifier ?? "com.opensource.zapp",
                        currentPID: ProcessInfo.processInfo.processIdentifier
                    )
                }.value
                NotificationCenter.default.post(name: .zappPrepareForUpdateRelaunch, object: nil)
                NSApp.terminate(nil)
            } catch {
                self.status = .error(error.localizedDescription)
                NotificationCenter.default.post(name: .zappUpdateStateChanged, object: nil)
            }
        }
    }

    private nonisolated static func stageAndLaunchUpdater(
        downloadedArchiveURL: URL,
        suggestedName: String,
        targetBundlePath: String,
        expectedBundleID: String,
        currentPID: Int32
    ) throws {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("ZappUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let ext = URL(fileURLWithPath: suggestedName).pathExtension.lowercased()
        let archiveCopy = stagingRoot.appendingPathComponent("release.\(ext.isEmpty ? "zip" : ext)")
        try? fm.removeItem(at: archiveCopy)
        try fm.moveItem(at: downloadedArchiveURL, to: archiveCopy)

        if ext == "dmg" {
            let mountPoint = stagingRoot.appendingPathComponent("dmg_mount", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            try runProcess("/usr/bin/hdiutil", args: ["attach", archiveCopy.path, "-nobrowse", "-readonly", "-mountpoint", mountPoint.path])
            defer {
                _ = try? runProcess("/usr/bin/hdiutil", args: ["detach", mountPoint.path, "-force"])
            }
            if let appInDMG = findAppBundle(in: mountPoint) {
                let dst = extractDir.appendingPathComponent(appInDMG.lastPathComponent)
                try runProcess("/usr/bin/ditto", args: [appInDMG.path, dst.path])
            }
        } else {
            try runProcess("/usr/bin/ditto", args: ["-xk", archiveCopy.path, extractDir.path])
        }

        guard let stagedAppURL = findAppBundle(in: extractDir) else {
            throw NSError(domain: "ZappUpdate", code: 10, userInfo: [NSLocalizedDescriptionKey: "No .app bundle found inside the downloaded update."])
        }

        if let stagedBundle = Bundle(url: stagedAppURL),
           let stagedID = stagedBundle.bundleIdentifier,
           stagedID != expectedBundleID {
            throw NSError(domain: "ZappUpdate", code: 11, userInfo: [NSLocalizedDescriptionKey: "Update bundle identifier mismatch (\(stagedID))."])
        }

        let execPath = stagedAppURL.appendingPathComponent("Contents/MacOS/Zapp").path
        guard fm.isExecutableFile(atPath: execPath) else {
            throw NSError(domain: "ZappUpdate", code: 12, userInfo: [NSLocalizedDescriptionKey: "Downloaded update archive is missing the Zapp executable."])
        }

        let script = """
        TARGET="$1"
        STAGED="$2"
        OLD_PID="$3"
        STAGE_ROOT="$4"
        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ $i -lt 50 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        BACKUP="${TARGET}.zapp_backup_$$"
        rm -rf "$BACKUP"
        if [ -e "$TARGET" ]; then
            mv "$TARGET" "$BACKUP" || exit 1
        fi
        if /usr/bin/ditto "$STAGED" "$TARGET"; then
            rm -rf "$BACKUP"
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R -trusted "$TARGET" 2>/dev/null || true
            rm -rf "$STAGE_ROOT"
            /usr/bin/open -n "$TARGET"
        else
            rm -rf "$TARGET"
            if [ -e "$BACKUP" ]; then
                mv "$BACKUP" "$TARGET"
            fi
            rm -rf "$STAGE_ROOT"
            exit 1
        fi
        """

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "zapp-updater", targetBundlePath, stagedAppURL.path, "\(currentPID)", stagingRoot.path]
        try helper.run()
    }

    private nonisolated static func findAppBundle(in root: URL) -> URL? {
        let fm = FileManager.default
        if let top = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            if let exact = top.first(where: { $0.lastPathComponent.lowercased() == "zapp.app" }) {
                return exact
            }
            if let anyApp = top.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return anyApp
            }
        }
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for case let item as URL in enumerator {
            if item.pathExtension.lowercased() == "app" {
                return item
            }
        }
        return nil
    }

    @discardableResult
    private nonisolated static func runProcess(_ executable: String, args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "ZappUpdate", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Update helper step failed (\(executable))."])
        }
        return p.terminationStatus
    }

    static func normalizeVersion(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("v") {
            trimmed.removeFirst()
        }
        if let dash = trimmed.firstIndex(of: "-") {
            trimmed = String(trimmed[..<dash])
        }
        return trimmed
    }

    static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let lParts = normalizeVersion(lhs).split(separator: ".").compactMap { Int($0) }
        let rParts = normalizeVersion(rhs).split(separator: ".").compactMap { Int($0) }
        let count = max(lParts.count, rParts.count)
        guard count > 0 else { return false }
        for idx in 0..<count {
            let l = idx < lParts.count ? lParts[idx] : 0
            let r = idx < rParts.count ? rParts[idx] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func selectMacAsset(from assets: [GitHubAssetDTO]) -> GitHubAssetDTO? {
        let nonZero = assets.filter { !$0.browserDownloadUrl.isEmpty }
        if let zipNamed = nonZero.first(where: { $0.name.lowercased().contains("zapp") && $0.name.lowercased().hasSuffix(".zip") }) {
            return zipNamed
        }
        if let zipAny = nonZero.first(where: { $0.name.lowercased().hasSuffix(".zip") }) {
            return zipAny
        }
        if let dmg = nonZero.first(where: { $0.name.lowercased().hasSuffix(".dmg") }) {
            return dmg
        }
        return nil
    }
}

private struct GitHubReleaseDTO: Decodable {
    let tagName: String
    let name: String?
    let body: String?
    let htmlUrl: String
    let draft: Bool?
    let assets: [GitHubAssetDTO]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlUrl = "html_url"
        case draft
        case assets
    }
}

private struct GitHubAssetDTO: Decodable {
    let name: String
    let browserDownloadUrl: String
    let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadUrl = "browser_download_url"
        case size
    }
}

private final class DownloadProgressClient: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private let onProgress: (Double) -> Void

    private init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    static func download(from url: URL, onProgress: @escaping (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let client = DownloadProgressClient(onProgress: onProgress)
            client.continuation = cont
            let config = URLSessionConfiguration.ephemeral
            let session = URLSession(configuration: config, delegate: client, delegateQueue: nil)
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(domain: "ZappUpdate", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))."])
            }
            let copied = FileManager.default.temporaryDirectory.appendingPathComponent("zapp-dl-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: location, to: copied)
            continuation?.resume(returning: copied)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, let cont = continuation {
            continuation = nil
            cont.resume(throwing: error)
            session.finishTasksAndInvalidate()
        }
    }
}

// MARK: - About Zapp Window

@MainActor
final class AboutUpdateWindowController: NSWindowController {
    static let shared = AboutUpdateWindowController()

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 390),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "About Zapp"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.isReleasedWhenClosed = false
        win.hidesOnDeactivate = false
        win.isMovableByWindowBackground = true
        super.init(window: win)
        win.contentViewController = NSHostingController(rootView: AboutZappView())
        centerOnScreen()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        centerOnScreen()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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

private struct AboutGlassBackground: NSViewRepresentable {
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

private struct AboutZappView: View {
    @ObservedObject private var updater = GitHubUpdateManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(spacing: 16) {
            // App Identity Header
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 72, height: 72)

                Text("Zapp")
                    .font(.system(size: 23, weight: .bold))

                Text("Version \(updater.currentVersion)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Capsule())

                Text("Screen capture, 60fps recording, Vision OCR, and clipboard studio for macOS.")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
            .padding(.top, 4)

            // Software Update Card
            VStack(alignment: .leading, spacing: 12) {
                statusRow

                if case .available(let release) = updater.status, !release.notes.isEmpty {
                    ScrollView {
                        Text(release.notes)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 86)
                    .padding(8)
                    .background(Color.primary.opacity(0.04))
                    .cornerRadius(8)
                }

                if case .downloading(let progress, _) = updater.status {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress)
                        Text("Downloading update… \(Int(round(progress * 100)))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }

                Divider()

                Toggle("Automatically check for new updates", isOn: $settings.autoCheckUpdates)
                    .font(.system(size: 12))
            }
            .padding(14)
            .background(Color.primary.opacity(0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(0.11), lineWidth: 1)
            )
            .cornerRadius(12)

            // Footer
            VStack(spacing: 6) {
                Button {
                    NSWorkspace.shared.open(updater.repositoryURL)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "link")
                            .font(.system(size: 11))
                        Text("github.com/\(updater.repositorySlug)")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)

                Text("Updates preserve all saved history, shortcuts, and clipboard clips.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 22)
        .frame(width: 420)
        .background(
            AboutGlassBackground()
                .ignoresSafeArea()
        )
    }

    @ViewBuilder
    private var statusRow: some View {
        switch updater.status {
        case .idle:
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Software Update")
                        .font(.subheadline.weight(.semibold))
                    Text("Check GitHub for the latest release.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Check for Updates") {
                    updater.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
            }

        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking for updates…")
                    .font(.subheadline.weight(.medium))
                Spacer()
            }

        case .upToDate(let checked):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Zapp is Up to Date")
                        .font(.subheadline.weight(.semibold))
                    Text("Checked \(checked.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Check for Updates") {
                    updater.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }

        case .available(let release):
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Update Available — v\(release.version)")
                        .font(.subheadline.weight(.bold))
                    Text(release.assetName ?? "Ready to install")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Update & Restart") {
                    updater.downloadAndInstallUpdate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
            }

        case .downloading(_, let release):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Downloading Zapp v\(release.version)…")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }

        case .installing(let release):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing v\(release.version) & restarting…")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }

        case .error(let msg):
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 17))
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't Check for Updates")
                        .font(.subheadline.weight(.semibold))
                    Text(msg)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Check Again") {
                    updater.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
        }
    }
}
