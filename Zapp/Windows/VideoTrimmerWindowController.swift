import Cocoa
import SwiftUI
import AVFoundation

@MainActor
final class VideoTrimmerWindowController: NSWindowController {
    private static var activeControllers: [VideoTrimmerWindowController] = []

    static func show(url: URL) {
        let controller = VideoTrimmerWindowController(videoURL: url)
        activeControllers.append(controller)
        controller.showWindow(nil)
        controller.centerOnScreen()
        DispatchQueue.main.async {
            controller.centerOnScreen()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private let videoURL: URL

    private init(videoURL: URL) {
        self.videoURL = videoURL
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Recording Studio — \(videoURL.lastPathComponent)"
        win.titlebarAppearsTransparent = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.minSize = NSSize(width: 840, height: 580)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.contentViewController = NSHostingController(rootView: VideoTrimmerView(url: videoURL) { [weak self] in
            self?.close()
        })
        centerOnScreen()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Self.activeControllers.removeAll { $0 === self }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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

private struct AVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }

    func updateNSView(_ nsView: PlayerLayerView, context: Context) {
        nsView.playerLayer.player = player
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }
    }
}

private struct StudioGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .underWindowBackground
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

private struct VideoTrimmerView: View {
    let url: URL
    let onClose: () -> Void

    @State private var player: AVPlayer
    @State private var durationSeconds: Double = 1.0
    @State private var currentSeconds: Double = 0.0
    @State private var startSeconds: Double = 0.0
    @State private var endSeconds: Double = 1.0
    @State private var playbackSpeed: Double = 1.0
    @State private var loopRange: Bool = true
    @State private var muteAudio: Bool = false
    @State private var isPlaying: Bool = false
    @State private var isExporting: Bool = false
    @State private var statusMessage: String = ""
    @State private var filmstrip: [NSImage] = []
    @State private var resolutionText: String = ""
    @State private var fileSizeText: String = ""
    @State private var timeObserverToken: Any?
    @State private var endObserverToken: Any?
    @State private var isSeekingToLoop: Bool = false

    private let speeds: [Double] = [0.5, 1.0, 1.25, 1.5, 2.0]

    init(url: URL, onClose: @escaping () -> Void) {
        self.url = url
        self.onClose = onClose
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VStack(spacing: 16) {
            // Top Metadata Header
            HStack(spacing: 12) {
                Image(systemName: "film")
                    .foregroundColor(.accentColor)
                Text(url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !resolutionText.isEmpty {
                    Text(resolutionText)
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08))
                        .cornerRadius(6)
                        .fixedSize()
                }
                if !fileSizeText.isEmpty {
                    Text(fileSizeText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize()
                }
                Spacer(minLength: 16)
                Button {
                    copyVideoFileToClipboard()
                } label: {
                    Label("Copy File", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()

                Button {
                    grabCurrentFrameToEditor()
                } label: {
                    Label("Grab Frame", systemImage: "camera.viewfinder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()

                Button(role: .destructive) {
                    deleteTake()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help("Delete Recording")
            }

            // Large Video Preview Area
            ZStack {
                AVPlayerSurface(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        togglePlay()
                    }

                if !isPlaying {
                    Button(action: togglePlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 64, height: 64)
                            .background(Color.black.opacity(0.62))
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 350, maxHeight: .infinity)

            // Filmstrip + Scrub Timeline + Trim Controls
            VStack(spacing: 14) {
                // Visual Filmstrip Bar with Playhead & Trim Range
                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    let dur = max(0.1, durationSeconds)
                    let startX = CGFloat(startSeconds / dur) * w
                    let endX = CGFloat(endSeconds / dur) * w
                    let curX = CGFloat(min(dur, max(0, currentSeconds)) / dur) * w

                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            if filmstrip.isEmpty {
                                Rectangle().fill(Color.black.opacity(0.3))
                            } else {
                                ForEach(0..<filmstrip.count, id: \.self) { i in
                                    Image(nsImage: filmstrip[i])
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: w / CGFloat(filmstrip.count), height: 44)
                                        .clipped()
                                }
                            }
                        }
                        .frame(height: 44)
                        .cornerRadius(7)

                        // Dim trimmed-out areas
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(Color.black.opacity(0.58))
                                .frame(width: max(0, startX))
                            Spacer(minLength: 0)
                            Rectangle()
                                .fill(Color.black.opacity(0.58))
                                .frame(width: max(0, w - endX))
                        }
                        .frame(height: 44)

                        // Active trim border
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.accentColor, lineWidth: 2)
                            .frame(width: max(4, endX - startX), height: 44)
                            .offset(x: startX)

                        // Live playhead cursor
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: 2.5, height: 50)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                            .offset(x: max(0, min(w - 2.5, curX - 1.25)))
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                let frac = max(0, min(1, val.location.x / w))
                                let t = Double(frac) * dur
                                currentSeconds = t
                                seek(to: t)
                            }
                    )
                }
                .frame(height: 50)

                // Trim Start / End & Playback Bar
                HStack(spacing: 14) {
                    Button(action: togglePlay) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 20)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .keyboardShortcut(.space, modifiers: [])

                    Text("\(formatTime(currentSeconds)) / \(formatTime(durationSeconds))")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .fixedSize()
                        .frame(minWidth: 112, alignment: .leading)

                    HStack(spacing: 8) {
                        Text("Start")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize()
                        Slider(value: $startSeconds, in: 0...max(0.1, endSeconds - 0.1)) { editing in
                            if editing {
                                pausePlayback()
                                seek(to: startSeconds)
                                currentSeconds = startSeconds
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Text("End")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize()
                        Slider(value: $endSeconds, in: min(durationSeconds, startSeconds + 0.1)...max(0.2, durationSeconds)) { editing in
                            if editing {
                                pausePlayback()
                                seek(to: endSeconds)
                                currentSeconds = endSeconds
                            }
                        }
                    }

                    Text("Clip: \(formatTime(max(0, endSeconds - startSeconds)))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.07))
                        .cornerRadius(6)
                }

                // Bottom Smart Options & Export Deck
                HStack(spacing: 14) {
                    HStack(spacing: 10) {
                        Picker("", selection: $playbackSpeed) {
                            ForEach(speeds, id: \.self) { sp in
                                Text(sp == 1.0 ? "1×" : String(format: "%g×", sp)).tag(sp)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .onChange(of: playbackSpeed) { _, newRate in
                            if isPlaying { player.rate = Float(newRate) }
                        }

                        Toggle("Loop", isOn: $loopRange)
                            .toggleStyle(.checkbox)
                            .fixedSize()

                        Toggle("Mute", isOn: $muteAudio)
                            .toggleStyle(.checkbox)
                            .fixedSize()
                            .onChange(of: muteAudio) { _, muted in
                                player.isMuted = muted
                            }
                    }

                    Spacer(minLength: 16)

                    if !statusMessage.isEmpty {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 10) {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        .buttonStyle(.bordered)
                        .fixedSize()

                        Button("Export GIF") {
                            exportGIF()
                        }
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .disabled(isExporting)

                        Button("Save Trimmed MP4") {
                            exportTrimmedMP4()
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                        .disabled(isExporting)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .cornerRadius(10)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .frame(minWidth: 840, idealWidth: 960, minHeight: 580, idealHeight: 680)
        .background(
            StudioGlassBackground()
                .ignoresSafeArea()
        )
        .onAppear {
            loadAssetDetails()
            installTimeObserver()
        }
        .onDisappear {
            cleanupPlayer()
        }
    }

    private func loadAssetDetails() {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let bytes = (attrs[.size] as? NSNumber)?.int64Value {
            fileSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        Task {
            let asset = AVURLAsset(url: url)
            if let cm = try? await asset.load(.duration) {
                let sec = max(0.2, CMTimeGetSeconds(cm))
                await MainActor.run {
                    durationSeconds = sec
                    startSeconds = 0
                    endSeconds = sec
                }
            }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let nat = try? await track.load(.naturalSize) {
                await MainActor.run {
                    resolutionText = "\(Int(abs(nat.width)))×\(Int(abs(nat.height)))"
                }
            }
            generateFilmstrip(asset: asset)
        }
    }

    private func generateFilmstrip(asset: AVURLAsset) {
        Task.detached(priority: .utility) {
            let cm = (try? await asset.load(.duration)) ?? CMTime(seconds: 1, preferredTimescale: 600)
            let total = max(0.2, CMTimeGetSeconds(cm))
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 140)
            let count = 12
            var imgs: [NSImage] = []
            for i in 0..<count {
                let t = (Double(i) + 0.5) / Double(count) * total
                if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
                    imgs.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                }
            }
            let snapshot = imgs
            await MainActor.run {
                self.filmstrip = snapshot
            }
        }
    }

    private func installTimeObserver() {
        player.actionAtItemEnd = .pause
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            let sec = CMTimeGetSeconds(time)
            guard sec.isFinite else { return }
            if !isSeekingToLoop {
                currentSeconds = sec
            }
            if isPlaying && !isSeekingToLoop && sec >= endSeconds - 0.03 {
                handleReachedEnd()
            }
        }
        if let item = player.currentItem {
            endObserverToken = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { _ in
                handleReachedEnd()
            }
        }
    }

    private func handleReachedEnd() {
        guard isPlaying, !isSeekingToLoop else { return }
        if loopRange {
            isSeekingToLoop = true
            let target = CMTime(seconds: max(0, startSeconds), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                DispatchQueue.main.async {
                    isSeekingToLoop = false
                    guard finished, isPlaying else { return }
                    currentSeconds = startSeconds
                    player.isMuted = muteAudio
                    player.playImmediately(atRate: Float(playbackSpeed))
                }
            }
        } else {
            pausePlayback()
            seek(to: startSeconds)
            currentSeconds = startSeconds
        }
    }

    private func cleanupPlayer() {
        player.pause()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObserverToken {
            NotificationCenter.default.removeObserver(endObserverToken)
            self.endObserverToken = nil
        }
    }

    private func togglePlay() {
        if isPlaying {
            pausePlayback()
        } else {
            player.isMuted = muteAudio
            isPlaying = true
            if currentSeconds < startSeconds || currentSeconds >= endSeconds - 0.05 {
                isSeekingToLoop = true
                let target = CMTime(seconds: max(0, startSeconds), preferredTimescale: 600)
                player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                    DispatchQueue.main.async {
                        isSeekingToLoop = false
                        guard finished, isPlaying else { return }
                        currentSeconds = startSeconds
                        player.playImmediately(atRate: Float(playbackSpeed))
                    }
                }
            } else {
                player.playImmediately(atRate: Float(playbackSpeed))
            }
        }
    }

    private func pausePlayback() {
        player.pause()
        isPlaying = false
    }

    private func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func formatTime(_ sec: Double) -> String {
        let clamped = max(0, sec)
        let mins = Int(clamped) / 60
        let secs = Int(clamped) % 60
        let tenths = Int((clamped.truncatingRemainder(dividingBy: 1.0)) * 10)
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }

    private func copyVideoFileToClipboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        ToastHUD.shared.show(message: "Video File Copied", subtitle: url.lastPathComponent)
    }

    private func grabCurrentFrameToEditor() {
        let asset = AVURLAsset(url: url)
        let t = currentSeconds
        Task.detached(priority: .userInitiated) {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
                await MainActor.run {
                    CaptureEngine.shared.presentCapturedImage(cg, sourceAppName: "Video Frame")
                }
            }
        }
    }

    private func deleteTake() {
        cleanupPlayer()
        try? FileManager.default.removeItem(at: url)
        ToastHUD.shared.show(message: "Recording Deleted", symbol: "trash")
        onClose()
    }

    private static func uniqueExportURL(folder: URL, baseName: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(baseName).\(ext)")
        var idx = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(baseName) (\(idx)).\(ext)")
            idx += 1
        }
        return url
    }

    private func exportTrimmedMP4() {
        pausePlayback()
        isExporting = true
        statusMessage = "Exporting MP4…"
        let folder = AppSettings.shared.resolveSaveFolderURL()
        let baseName = url.deletingPathExtension().lastPathComponent + " trimmed"
        let outURL = Self.uniqueExportURL(folder: folder, baseName: baseName, ext: "mp4")
        let outName = outURL.lastPathComponent

        let asset = AVURLAsset(url: url)
        let start = CMTime(seconds: startSeconds, preferredTimescale: 600)
        let dur = CMTime(seconds: max(0.1, endSeconds - startSeconds), preferredTimescale: 600)
        let range = CMTimeRange(start: start, duration: dur)
        let speed = playbackSpeed

        Task {
            do {
                let composition = AVMutableComposition()
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                if let vt = videoTracks.first,
                   let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    if let tx = try? await vt.load(.preferredTransform) {
                        compVideo.preferredTransform = tx
                    }
                    try compVideo.insertTimeRange(range, of: vt, at: .zero)
                    if abs(speed - 1.0) > 0.01 {
                        let scaled = CMTime(seconds: max(0.1, dur.seconds / speed), preferredTimescale: 600)
                        compVideo.scaleTimeRange(CMTimeRange(start: .zero, duration: dur), toDuration: scaled)
                    }
                }
                if !muteAudio {
                    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                    for at in audioTracks {
                        if let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                            try? compAudio.insertTimeRange(range, of: at, at: .zero)
                            if abs(speed - 1.0) > 0.01 {
                                let scaled = CMTime(seconds: max(0.1, dur.seconds / speed), preferredTimescale: 600)
                                compAudio.scaleTimeRange(CMTimeRange(start: .zero, duration: dur), toDuration: scaled)
                            }
                        }
                    }
                }
                guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
                    throw NSError(domain: "ZappTrim", code: 1)
                }
                session.outputURL = outURL
                session.outputFileType = .mp4
                await session.export()
                guard session.status == .completed else {
                    throw session.error ?? NSError(domain: "ZappTrim", code: 2, userInfo: [NSLocalizedDescriptionKey: "Video export did not complete."])
                }
                await MainActor.run {
                    isExporting = false
                    statusMessage = "Saved \(outName)"
                    ToastHUD.shared.show(message: "Trimmed Video Saved", subtitle: outName)
                    NSWorkspace.shared.activateFileViewerSelecting([outURL])
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    statusMessage = "Trim failed"
                }
            }
        }
    }

    private func exportGIF() {
        pausePlayback()
        isExporting = true
        statusMessage = "Rendering GIF…"
        let folder = AppSettings.shared.resolveSaveFolderURL()
        let baseName = url.deletingPathExtension().lastPathComponent
        let outURL = Self.uniqueExportURL(folder: folder, baseName: baseName, ext: "gif")
        let outName = outURL.lastPathComponent

        let asset = AVURLAsset(url: url)
        let start = startSeconds
        let end = endSeconds
        let speed = playbackSpeed

        Task.detached(priority: .userInitiated) {
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero

            let sourceStep = 0.1 * speed
            var times: [CMTime] = []
            var t = start
            while t <= end && times.count < 200 {
                times.append(CMTime(seconds: t, preferredTimescale: 600))
                t += max(0.03, sourceStep)
            }

            var frames: [CGImage] = []
            for cm in times {
                if let cg = try? gen.copyCGImage(at: cm, actualTime: nil) {
                    frames.append(cg)
                }
            }

            do {
                let delays = [Double](repeating: 0.1, count: frames.count)
                try GifExporter.exportAnimatedGIF(frames: frames, frameDelays: delays, to: outURL)
                await MainActor.run {
                    isExporting = false
                    statusMessage = "Saved \(outName)"
                    ToastHUD.shared.show(message: "GIF Exported", subtitle: outName)
                    NSWorkspace.shared.activateFileViewerSelecting([outURL])
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    statusMessage = "GIF failed"
                }
            }
        }
    }
}
