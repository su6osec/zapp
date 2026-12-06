import Cocoa
import ScreenCaptureKit
import AVFoundation
import CoreVideo
import AudioToolbox
import SwiftUI

enum RecordingDrawTool: String, CaseIterable {
    case none = "Cursor (Pass-through)"
    case laser = "Laser Pointer (Auto-Fade)"
    case pen = "Freehand Pen"
    case highlighter = "Highlighter"
    case arrow = "Draw Arrow"
    case rectangle = "Draw Rectangle"
    case oval = "Draw Oval"
    case stepCounter = "Numbered Steps (1, 2, 3…)"
    case spotlight = "Focus Spotlight"

    var symbolName: String {
        switch self {
        case .none: return "cursorarrow"
        case .laser: return "sparkles"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .stepCounter: return "1.circle.fill"
        case .spotlight: return "flashlight.on.fill"
        }
    }

    var shortLabel: String {
        switch self {
        case .none: return "Cursor"
        case .laser: return "Laser"
        case .pen: return "Pen"
        case .highlighter: return "Highlight"
        case .arrow: return "Arrow"
        case .rectangle: return "Rect"
        case .oval: return "Oval"
        case .stepCounter: return "Steps"
        case .spotlight: return "Focus"
        }
    }
}

extension Notification.Name {
    static let zappRecordingStateChanged = Notification.Name("com.opensource.zapp.recordingStateChanged")
}

final class ScreenRecorder: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var sessionStarted = false

    private var isGIFMode = false
    private var gifFrames: [CGImage] = []
    private var timer: Timer?
    private let sampleQueue = DispatchQueue(label: "com.opensource.zapp.recorder", qos: .userInteractive)
    private var streamPaused = false
    private var streamMicMuted = false

    private(set) var isRecording = false
    private(set) var isPaused = false
    private(set) var isMicMuted = false
    private(set) var hasMicActive = false
    private(set) var elapsedSeconds: Int = 0
    private(set) var activeDrawTool: RecordingDrawTool = .none
    private(set) var activeDrawColor: NSColor = .systemRed
    private(set) var isDrawDrawerOpen: Bool = false
    private(set) var showClickHighlight: Bool = true
    private(set) var showKeystrokeHUD: Bool = false
    var hasDrawings: Bool { annotationOverlay?.hasDrawings ?? false }
    var nextStepNumber: Int { annotationOverlay?.nextStepNumber ?? 1 }

    private var activeStartDate = Date()
    private var accumulatedSeconds: TimeInterval = 0
    private var lastSamplePTS: CMTime?
    private var firstSessionPTS: CMTime?
    private var pauseStartPTS: CMTime?
    private var totalPausedCMTime: CMTime = .zero
    private var showedWebcamForRecording = false
    private var cancelledBeforeStart = false
    private var micMixedIntoSystemAudio = false
    private var pendingMicMonoSamples: [Float] = []
    private var currentScreen: NSScreen?
    private var currentRegionRect: CGRect = .zero

    private var annotationOverlay: RecordingAnnotationOverlayWindow?
    private var controlHUD: RecordingControlHUDPanel?
    private var countdownOverlay: RecordingCountdownOverlay?
    private var onFinished: ((URL?) -> Void)?

    /// Caps the encoded size for the "1080" quality choice; every other choice keeps the
    /// native (Retina) size so "Best" really is the display's full resolution.
    private static func qualityScaledSize(width: Int, height: Int) -> (Int, Int) {
        guard AppSettings.shared.recordQuality == "1080" else { return (width, height) }
        let longEdge = max(width, height)
        guard longEdge > 1920 else { return (width, height) }
        let factor = 1920.0 / Double(longEdge)
        let w = max(16, (Int(Double(width) * factor) / 2) * 2)
        let h = max(16, (Int(Double(height) * factor) / 2) * 2)
        return (w, h)
    }

    /// Scales bitrate cleanly for crisp UI text & smooth 60fps gradients.
    private static func bitrate(width: Int, height: Int, fps: Int) -> Int {
        let raw = Double(width * height) * Double(max(1, fps)) * 0.16
        return Int(min(80_000_000, max(10_000_000, raw)))
    }

    func startRecording(screen: NSScreen, regionRect: CGRect, completion: @escaping (URL?) -> Void) {
        self.onFinished = completion
        self.cancelledBeforeStart = false
        self.showClickHighlight = AppSettings.shared.recordClickHighlight
        self.showKeystrokeHUD = AppSettings.shared.recordKeystrokeHUD
        self.isGIFMode = (AppSettings.shared.recordingFormat == "gif")
        self.gifFrames.removeAll()
        self.isPaused = false
        self.isMicMuted = false
        self.streamPaused = false
        self.streamMicMuted = false
        self.elapsedSeconds = 0
        self.accumulatedSeconds = 0
        self.totalPausedCMTime = .zero
        self.pauseStartPTS = nil
        self.lastSamplePTS = nil
        self.firstSessionPTS = nil
        self.sessionStarted = false
        self.audioInput = nil
        self.micInput = nil
        self.micMixedIntoSystemAudio = false
        self.pendingMicMonoSamples.removeAll()
        self.currentScreen = screen
        self.currentRegionRect = regionRect

        let captureAudio = !isGIFMode && AppSettings.shared.recordSystemAudio
        let micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let captureMic = !isGIFMode && AppSettings.shared.recordMicrophone && micAuthorized
        self.hasMicActive = captureMic

        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        let scale = screen.backingScaleFactor
        let screenFrame = screen.frame

        let folder = AppSettings.shared.resolveSaveFolderURL()
        let base = ExportManager.generateConfiguredFilename(
            sourceAppName: "Recording",
            width: Int(regionRect.width),
            height: Int(regionRect.height),
            mediaType: "Video",
            incrementCounter: true
        )
        let ext = isGIFMode ? "gif" : "mp4"
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(suffix)).\(ext)")
            suffix += 1
        }
        self.outputURL = url

        Task { @MainActor in
            if AppSettings.shared.recordCountdownEnabled {
                guard let targetScreen = NSScreen.screens.first(where: {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
                }) ?? NSScreen.main ?? NSScreen.screens.first else {
                    completion(nil)
                    return
                }
                let overlay = RecordingCountdownOverlay(screen: targetScreen, regionRect: regionRect)
                self.countdownOverlay = overlay
                let completedCountdown = await overlay.runCountdown()
                self.countdownOverlay = nil
                if !completedCountdown || self.cancelledBeforeStart {
                    completion(nil)
                    return
                }
            }

            guard let targetScreen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
            }) ?? NSScreen.main ?? NSScreen.screens.first else {
                completion(nil)
                return
            }
            let hud = RecordingControlHUDPanel(recorder: self, screen: targetScreen, regionRect: regionRect)
            hud.orderFrontRegardless()
            self.controlHUD = hud
            let hudWindowID: CGWindowID = hud.windowNumber > 0 ? CGWindowID(hud.windowNumber) : 0
            if hudWindowID != 0 {
                try? await Task.sleep(nanoseconds: 45_000_000)
            }

            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                    self.controlHUD?.close()
                    self.controlHUD = nil
                    completion(nil)
                    return
                }

                // Exclude the floating recording HUD pill so controls stay visible cleanly without entering the video
                let excludedWindows = hudWindowID != 0 ? content.windows.filter { $0.windowID == hudWindowID } : []
                let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

                let nativeW = max(16, (Int(regionRect.width * scale) / 2) * 2)
                let nativeH = max(16, (Int(regionRect.height * scale) / 2) * 2)
                let (pixelW, pixelH) = Self.qualityScaledSize(width: nativeW, height: nativeH)
                let fps = isGIFMode ? 12 : 60

                let config = SCStreamConfiguration()
                config.sourceRect = regionRect
                config.width = pixelW
                config.height = pixelH
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.queueDepth = 6
                // Capture in Display P3 and tag the H.264 stream with matching NCLC Display P3 color properties
                // so QuickTime, Safari, and social platforms render vivid, true screen colors without washout.
                config.colorSpaceName = CGColorSpace.displayP3
                if captureAudio {
                    config.capturesAudio = true
                    config.sampleRate = 48000
                    config.channelCount = 2
                }
                if #available(macOS 15.0, *), captureMic {
                    config.captureMicrophone = true
                    if let micID = AVCaptureDevice.default(for: .audio)?.uniqueID {
                        config.microphoneCaptureDeviceID = micID
                    }
                }

                if !isGIFMode {
                    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
                    let settings: [String: Any] = [
                        AVVideoCodecKey: AVVideoCodecType.h264,
                        AVVideoWidthKey: pixelW,
                        AVVideoHeightKey: pixelH,
                        AVVideoColorPropertiesKey: [
                            AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                        ],
                        AVVideoCompressionPropertiesKey: [
                            AVVideoAverageBitRateKey: Self.bitrate(width: pixelW, height: pixelH, fps: fps),
                            AVVideoMaxKeyFrameIntervalKey: fps * 2,
                            AVVideoAllowFrameReorderingKey: true,
                            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                        ]
                    ]
                    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                    input.expectsMediaDataInRealTime = true
                    let pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                        assetWriterInput: input,
                        sourcePixelBufferAttributes: [
                            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                            kCVPixelBufferWidthKey as String: pixelW,
                            kCVPixelBufferHeightKey as String: pixelH
                        ]
                    )
                    if writer.canAdd(input) {
                        writer.add(input)
                    }

                    if captureAudio {
                        var stereoLayout = AudioChannelLayout()
                        stereoLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
                        let stereoLayoutData = Data(bytes: &stereoLayout, count: MemoryLayout<AudioChannelLayout>.size)
                        let aacSettings: [String: Any] = [
                            AVFormatIDKey: kAudioFormatMPEG4AAC,
                            AVSampleRateKey: 48000,
                            AVNumberOfChannelsKey: 2,
                            AVChannelLayoutKey: stereoLayoutData,
                            AVEncoderBitRateKey: 192_000
                        ]
                        let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
                        aIn.expectsMediaDataInRealTime = true
                        if writer.canAdd(aIn) {
                            writer.add(aIn)
                            self.audioInput = aIn
                            // Mix microphone voice directly into the single stereo track so every MP4 player plays both
                            self.micMixedIntoSystemAudio = captureMic
                        }
                    } else if #available(macOS 15.0, *), captureMic {
                        var monoLayout = AudioChannelLayout()
                        monoLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
                        let monoLayoutData = Data(bytes: &monoLayout, count: MemoryLayout<AudioChannelLayout>.size)
                        let micSettings: [String: Any] = [
                            AVFormatIDKey: kAudioFormatMPEG4AAC,
                            AVSampleRateKey: 48000,
                            AVNumberOfChannelsKey: 1,
                            AVChannelLayoutKey: monoLayoutData,
                            AVEncoderBitRateKey: 128_000
                        ]
                        let mIn = AVAssetWriterInput(mediaType: .audio, outputSettings: micSettings)
                        mIn.expectsMediaDataInRealTime = true
                        if writer.canAdd(mIn) {
                            writer.add(mIn)
                            self.micInput = mIn
                        }
                    }

                    self.assetWriter = writer
                    self.videoInput = input
                    self.adaptor = pixelAdaptor
                }

                let scStream = SCStream(filter: filter, configuration: config, delegate: nil)
                try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
                if captureAudio {
                    try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
                }
                if #available(macOS 15.0, *), captureMic {
                    try scStream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
                }
                try await scStream.startCapture()
                if cancelledBeforeStart {
                    try? scStream.removeStreamOutput(self, type: .screen)
                    if captureAudio { try? scStream.removeStreamOutput(self, type: .audio) }
                    if #available(macOS 15.0, *), captureMic { try? scStream.removeStreamOutput(self, type: .microphone) }
                    try? await scStream.stopCapture()
                    self.controlHUD?.close()
                    self.controlHUD = nil
                    WebcamBubbleController.shared.hide()
                    completion(nil)
                    return
                }
                self.stream = scStream

                await MainActor.run {
                    self.isRecording = true
                    self.activeStartDate = Date()
                    self.setupAnnotationOverlay(screenFrame: screenFrame, regionRect: regionRect)
                    if AppSettings.shared.recordWebcamBubble {
                        self.showedWebcamForRecording = !WebcamBubbleController.shared.isVisible
                        let targetScreen = NSScreen.screens.first(where: {
                            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
                        }) ?? NSScreen.main
                        WebcamBubbleController.shared.show(near: regionRect, screen: targetScreen, forceTopCenter: true)
                    } else {
                        self.showedWebcamForRecording = false
                    }
                    self.startTimer()
                    NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
                }
            } catch {
                await MainActor.run {
                    self.isRecording = false
                    self.controlHUD?.close()
                    self.controlHUD = nil
                    NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
                    ToastHUD.shared.show(message: "Recording Failed", symbol: "xmark.octagon.fill", subtitle: error.localizedDescription)
                    completion(nil)
                }
            }
        }
    }

    func togglePause() {
        guard isRecording else { return }
        if isPaused {
            activeStartDate = Date()
            isPaused = false
            sampleQueue.async { [weak self] in
                guard let self else { return }
                if let pStart = self.pauseStartPTS, let last = self.lastSamplePTS {
                    let delta = CMTimeSubtract(last, pStart)
                    if delta.isValid && delta.seconds > 0 {
                        self.totalPausedCMTime = CMTimeAdd(self.totalPausedCMTime, delta)
                    }
                }
                self.pauseStartPTS = nil
                self.streamPaused = false
            }
        } else {
            accumulatedSeconds += Date().timeIntervalSince(activeStartDate)
            isPaused = true
            sampleQueue.async { [weak self] in
                guard let self else { return }
                self.pauseStartPTS = self.lastSamplePTS
                self.streamPaused = true
            }
        }
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func toggleMicMute() {
        guard hasMicActive else { return }
        isMicMuted.toggle()
        let muted = isMicMuted
        sampleQueue.async { [weak self] in
            guard let self else { return }
            self.streamMicMuted = muted
            if muted {
                self.pendingMicMonoSamples.removeAll()
            }
        }
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func toggleQuickDraw() {
        isDrawDrawerOpen.toggle()
        if !isDrawDrawerOpen && activeDrawTool != .none {
            setDrawTool(.none)
        } else if isDrawDrawerOpen && activeDrawTool == .none {
            setDrawTool(.pen)
        } else {
            NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
        }
    }

    func toggleWebcamBubble() {
        MainActor.assumeIsolated {
            if WebcamBubbleController.shared.isVisible {
                WebcamBubbleController.shared.hide()
            } else {
                WebcamBubbleController.shared.show(near: currentRegionRect, screen: currentScreen, forceTopCenter: true)
            }
        }
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func toggleClickHighlight() {
        showClickHighlight.toggle()
        AppSettings.shared.recordClickHighlight = showClickHighlight
        annotationOverlay?.setShowClickHighlight(showClickHighlight)
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func toggleKeystrokeHUD() {
        showKeystrokeHUD.toggle()
        AppSettings.shared.recordKeystrokeHUD = showKeystrokeHUD
        annotationOverlay?.setShowKeystrokeHUD(showKeystrokeHUD)
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func toggleKeystrokeSound() {
        AppSettings.shared.recordKeystrokeSound.toggle()
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func setDrawTool(_ tool: RecordingDrawTool) {
        activeDrawTool = tool
        if tool != .none { isDrawDrawerOpen = true }
        annotationOverlay?.setTool(tool)
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func setDrawColor(_ color: NSColor) {
        activeDrawColor = color
        annotationOverlay?.setColor(color)
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func undoLastDrawing() {
        annotationOverlay?.undoLast()
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func resetDrawStepCounter() {
        annotationOverlay?.resetSteps()
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func clearDrawings() {
        annotationOverlay?.clearAll()
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func stopRecording() {
        cancelledBeforeStart = true
        let wasRecording = isRecording
        isRecording = false
        timer?.invalidate()
        timer = nil
        showedWebcamForRecording = false

        // Always turn off Face Cam hardware & floating HUD immediately when recording stops
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                WebcamBubbleController.shared.hide()
                countdownOverlay?.cancel()
            }
            countdownOverlay = nil
            controlHUD?.close()
            controlHUD = nil
            annotationOverlay?.close()
            annotationOverlay = nil
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    WebcamBubbleController.shared.hide()
                    self.countdownOverlay?.cancel()
                }
                self.countdownOverlay = nil
                self.controlHUD?.close()
                self.controlHUD = nil
                self.annotationOverlay?.close()
                self.annotationOverlay = nil
            }
        }

        guard wasRecording else { return }

        let capturedStream = stream
        stream = nil
        let hadAudio = (audioInput != nil)
        let hadMic = (micInput != nil)

        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)

        Task {
            if let capturedStream {
                try? capturedStream.removeStreamOutput(self, type: .screen)
                if hadAudio { try? capturedStream.removeStreamOutput(self, type: .audio) }
                if #available(macOS 15.0, *), hadMic { try? capturedStream.removeStreamOutput(self, type: .microphone) }
                try? await capturedStream.stopCapture()
            }
            if isGIFMode {
                if let url = outputURL, !gifFrames.isEmpty {
                    let delays = [Double](repeating: 1.0 / 12.0, count: gifFrames.count)
                    try? GifExporter.exportAnimatedGIF(frames: gifFrames, frameDelays: delays, to: url)
                }
            } else {
                videoInput?.markAsFinished()
                audioInput?.markAsFinished()
                micInput?.markAsFinished()
                await assetWriter?.finishWriting()
            }

            videoInput = nil
            audioInput = nil
            micInput = nil
            adaptor = nil
            assetWriter = nil

            await MainActor.run {
                NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
                let url = self.outputURL
                self.onFinished?(url)
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        var isMicrophoneSample = false
        if #available(macOS 15.0, *) {
            isMicrophoneSample = (type == .microphone)
        }
        if type == .audio || isMicrophoneSample {
            guard !isGIFMode, !streamPaused, sessionStarted,
                  let writer = assetWriter, writer.status == .writing else { return }

            if isMicrophoneSample && streamMicMuted {
                return
            }

            if isMicrophoneSample && micMixedIntoSystemAudio {
                let mono = Self.extractMonoFloatSamples(from: sampleBuffer)
                if !mono.isEmpty {
                    pendingMicMonoSamples.append(contentsOf: mono)
                    if pendingMicMonoSamples.count > 24_000 {
                        pendingMicMonoSamples.removeFirst(pendingMicMonoSamples.count - 24_000)
                    }
                }
                return
            }

            let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let adjustedPTS = CMTimeSubtract(rawPTS, totalPausedCMTime)
            if let firstSessionPTS, CMTimeCompare(adjustedPTS, firstSessionPTS) < 0 {
                return
            }

            let targetInput = (type == .audio) ? audioInput : micInput
            guard let aInput = targetInput, aInput.isReadyForMoreMediaData else { return }

            if type == .audio && micMixedIntoSystemAudio && !pendingMicMonoSamples.isEmpty {
                if let mixed = Self.makeMixedAudioSampleBuffer(
                    from: sampleBuffer,
                    pts: adjustedPTS,
                    micSamples: &pendingMicMonoSamples
                ) {
                    aInput.append(mixed)
                    return
                }
            }

            if CMTimeCompare(totalPausedCMTime, .zero) != 0,
               let shifted = Self.copySampleBuffer(sampleBuffer, newPTS: adjustedPTS) {
                aInput.append(shifted)
            } else {
                aInput.append(sampleBuffer)
            }
            return
        }

        guard type == .screen,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lastSamplePTS = rawPTS

        if streamPaused {
            if pauseStartPTS == nil { pauseStartPTS = rawPTS }
            return
        }

        if isGIFMode {
            if gifFrames.count < 240 {
                let ci = CIImage(cvPixelBuffer: pixelBuffer)
                let ctx = CIContext()
                if let cg = ctx.createCGImage(ci, from: ci.extent) {
                    gifFrames.append(cg)
                }
            }
            return
        }

        guard let writer = assetWriter, let input = videoInput, let adaptor else { return }
        let adjustedPTS = CMTimeSubtract(rawPTS, totalPausedCMTime)

        if writer.status == .unknown {
            writer.startWriting()
            writer.startSession(atSourceTime: adjustedPTS)
            firstSessionPTS = adjustedPTS
            sessionStarted = true
        }

        if writer.status == .writing, input.isReadyForMoreMediaData {
            adaptor.append(pixelBuffer, withPresentationTime: adjustedPTS)
        }
    }

    private static func copySampleBuffer(_ sampleBuffer: CMSampleBuffer, newPTS: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count)
        for i in 0..<timings.count {
            timings[i].presentationTimeStamp = newPTS
            timings[i].decodeTimeStamp = .invalid
        }
        var copy: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copy
        )
        return copy
    }

    private static func extractMonoFloatSamples(from sampleBuffer: CMSampleBuffer) -> [Float] {
        guard let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) else { return [] }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 else { return [] }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        guard frameCount > 0 else { return [] }

        var neededSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard neededSize > 0 else { return [] }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: neededSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return [] }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        var out = [Float](repeating: 0, count: frameCount)
        if nonInterleaved {
            let bCount = min(buffers.count, channels)
            for b in 0..<bCount {
                guard let data = buffers[b].mData else { continue }
                let ptr = data.assumingMemoryBound(to: Float.self)
                let scale = 1.0 / Float(bCount)
                for i in 0..<frameCount {
                    out[i] += ptr[i] * scale
                }
            }
        } else if let data = buffers.first?.mData {
            let ptr = data.assumingMemoryBound(to: Float.self)
            let scale = 1.0 / Float(channels)
            for i in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += ptr[i * channels + ch]
                }
                out[i] = sum * scale
            }
        }
        return out
    }

    private static func makeMixedAudioSampleBuffer(
        from sysBuffer: CMSampleBuffer,
        pts: CMTime,
        micSamples: inout [Float]
    ) -> CMSampleBuffer? {
        guard let fmt = CMSampleBufferGetFormatDescription(sysBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) else { return nil }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 else { return nil }
        let frameCount = CMSampleBufferGetNumSamples(sysBuffer)
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        guard frameCount > 0 else { return nil }

        var neededSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sysBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard neededSize > 0 else { return nil }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: neededSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        var blockBuffer: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sysBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: neededSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == noErr else { return nil }

        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        guard let pcmFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: asbd.mSampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: !nonInterleaved
        ), let pcmBuf = AVAudioPCMBuffer(pcmFormat: pcmFmt, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        pcmBuf.frameLength = AVAudioFrameCount(frameCount)

        let srcBuffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        let mixCount = min(frameCount, micSamples.count)

        if nonInterleaved, let dstChannels = pcmBuf.floatChannelData {
            let activeCh = min(channels, srcBuffers.count)
            for ch in 0..<activeCh {
                guard let srcData = srcBuffers[ch].mData else { continue }
                let src = srcData.assumingMemoryBound(to: Float.self)
                let dst = dstChannels[ch]
                for i in 0..<frameCount {
                    let micVal = (i < mixCount) ? micSamples[i] : 0
                    dst[i] = max(-0.98, min(0.98, src[i] + micVal))
                }
            }
        } else if !nonInterleaved,
                  let srcData = srcBuffers.first?.mData,
                  let dstData = pcmBuf.mutableAudioBufferList.pointee.mBuffers.mData {
            let src = srcData.assumingMemoryBound(to: Float.self)
            let dst = dstData.assumingMemoryBound(to: Float.self)
            for i in 0..<frameCount {
                let micVal = (i < mixCount) ? micSamples[i] : 0
                for ch in 0..<channels {
                    let idx = i * channels + ch
                    dst[idx] = max(-0.98, min(0.98, src[idx] + micVal))
                }
            }
        } else {
            return nil
        }

        if mixCount > 0 {
            micSamples.removeFirst(mixCount)
        }

        var outSample: CMSampleBuffer?
        var outFormat: CMAudioFormatDescription?
        var localASBD = asbd
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &localASBD,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &outFormat
        ) == noErr, let outFormat else { return nil }

        guard CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: outFormat,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: [CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
                presentationTimeStamp: pts,
                decodeTimeStamp: .invalid
            )],
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &outSample
        ) == noErr, let outSample else { return nil }

        guard CMSampleBufferSetDataBufferFromAudioBufferList(
            outSample,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            bufferList: pcmBuf.audioBufferList
        ) == noErr else { return nil }

        return outSample
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let total = self.isPaused
                ? self.accumulatedSeconds
                : self.accumulatedSeconds + Date().timeIntervalSince(self.activeStartDate)
            self.elapsedSeconds = max(0, Int(total))
            NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
        }
    }

    private func setupAnnotationOverlay(screenFrame: CGRect, regionRect: CGRect) {
        let overlay = RecordingAnnotationOverlayWindow(screenFrame: screenFrame, regionRect: regionRect)
        overlay.setShowClickHighlight(showClickHighlight)
        overlay.setShowKeystrokeHUD(showKeystrokeHUD)
        overlay.orderFrontRegardless()
        annotationOverlay = overlay
    }
}

// MARK: - Live Screen Drawing & Visual Guides Overlay (Captured into Recording)

private final class RecordingAnnotationOverlayWindow: NSWindow {
    private let drawView: RecordingOverlayDrawView
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var showClicks = true
    private var showKeys = false

    var hasDrawings: Bool { drawView.hasAnnotations }
    var nextStepNumber: Int { drawView.nextStepNumber }

    init(screenFrame: CGRect, regionRect: CGRect) {
        let winRect = NSRect(
            x: screenFrame.minX + regionRect.minX,
            y: screenFrame.maxY - regionRect.maxY,
            width: regionRect.width,
            height: regionRect.height
        )
        drawView = RecordingOverlayDrawView(frame: NSRect(origin: .zero, size: winRect.size))
        super.init(contentRect: winRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = drawView
        installEventMonitors()
    }

    deinit {
        removeEventMonitors()
    }

    override func close() {
        drawView.stopEffectsTimer()
        removeEventMonitors()
        super.close()
    }

    func setShowClickHighlight(_ show: Bool) {
        showClicks = show
    }

    func setShowKeystrokeHUD(_ show: Bool) {
        showKeys = show
        if !show { drawView.clearKeystroke() }
    }

    private func installEventMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] evt in
            self?.handleMouseClick(isRight: evt.type == .rightMouseDown)
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] evt in
            self?.handleMouseClick(isRight: evt.type == .rightMouseDown)
            return evt
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] evt in
            self?.handleKeystroke(evt)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] evt in
            self?.handleKeystroke(evt)
            return evt
        }
    }

    private func removeEventMonitors() {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m); localMouseMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
    }

    private func handleMouseClick(isRight: Bool) {
        guard showClicks else { return }
        let globalPt = NSEvent.mouseLocation
        guard frame.contains(globalPt) else { return }
        let localPt = NSPoint(x: globalPt.x - frame.minX, y: frame.maxY - globalPt.y)
        DispatchQueue.main.async { [weak self] in
            self?.drawView.addClickRipple(at: localPt, isRightClick: isRight)
        }
    }

    private func handleKeystroke(_ event: NSEvent) {
        guard showKeys else { return }
        guard !Self.isFocusedSecureTextInput() else { return }
        guard let tokens = Self.formatKeystrokeTokens(event), !tokens.isEmpty else { return }
        let shouldPlaySound = AppSettings.shared.recordKeystrokeSound && !event.isARepeat
        let soundStyle = AppSettings.shared.recordKeystrokeSoundStyle
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let specialKeyCodes: Set<Int> = [36, 48, 49, 51, 53, 76, 117]
        let isSpecialKey = !mods.subtracting([.shift]).isEmpty || specialKeyCodes.contains(Int(event.keyCode))
        DispatchQueue.main.async { [weak self] in
            if shouldPlaySound {
                KeystrokeSoundPlayer.shared.play(style: soundStyle, isSpecialKey: isSpecialKey)
            }
            self?.drawView.showKeystroke(tokens)
        }
    }

    private static func isFocusedSecureTextInput() -> Bool {
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused else { return false }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(el as! AXUIElement, kAXSubroleAttribute as CFString, &subrole)
        return (subrole as? String) == "AXSecureTextField"
    }

    private static func formatKeystrokeTokens(_ event: NSEvent) -> [String]? {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        var tokens: [String] = []
        if mods.contains(.control) { tokens.append("⌃") }
        if mods.contains(.option) { tokens.append("⌥") }
        if mods.contains(.shift) { tokens.append("⇧") }
        if mods.contains(.command) { tokens.append("⌘") }

        let keyName: String? = switch Int(event.keyCode) {
        case 36, 76: "↩"
        case 48: "⇥"
        case 49: "Space"
        case 51: "⌫"
        case 117: "⌦"
        case 53: "⎋"
        case 115: "↖"
        case 119: "↘"
        case 116: "⇞"
        case 121: "⇟"
        case 123: "←"
        case 124: "→"
        case 125: "↓"
        case 126: "↑"
        case 122: "F1"
        case 120: "F2"
        case 99: "F3"
        case 118: "F4"
        case 96: "F5"
        case 97: "F6"
        case 98: "F7"
        case 100: "F8"
        case 101: "F9"
        case 109: "F10"
        case 103: "F11"
        case 111: "F12"
        default: {
            guard let ch = event.charactersIgnoringModifiers?.uppercased(), !ch.isEmpty else { return nil }
            let clean = ch.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasControl = clean.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
            return (clean.isEmpty || hasControl) ? nil : clean
        }()
        }
        guard let keyName else { return nil }
        tokens.append(keyName)
        return tokens
    }

    func setTool(_ tool: RecordingDrawTool) {
        drawView.tool = tool
        ignoresMouseEvents = (tool == .none)
        if tool != .none {
            makeKeyAndOrderFront(nil)
            NSCursor.crosshair.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func setColor(_ color: NSColor) {
        drawView.drawColor = color
    }

    func undoLast() {
        drawView.undoLast()
    }

    func resetSteps() {
        drawView.resetSteps()
    }

    func clearAll() {
        drawView.clear()
    }
}

private final class RecordingOverlayDrawView: NSView {
    private struct LaserStroke {
        var points: [CGPoint]
        var color: NSColor
        var releasedAt: TimeInterval?
    }

    private struct ClickRipple {
        var center: CGPoint
        var color: NSColor
        var startedAt: TimeInterval
    }

    var tool: RecordingDrawTool = .none
    var drawColor: NSColor = .systemRed
    private var annotations: [ZappAnnotation] = []
    private var draft: ZappAnnotation?
    private var laserStrokes: [LaserStroke] = []
    private var activeLaser: LaserStroke?
    private var clickRipples: [ClickRipple] = []
    private var keystrokeTokens: [String] = []
    private var keystrokeShownAt: TimeInterval = 0
    private var keystrokeUntil: TimeInterval = 0
    private var effectsTimer: Timer?
    private var startPt: CGPoint = .zero
    private(set) var nextStepNumber = 1
    var hasAnnotations: Bool { !annotations.isEmpty || draft != nil }

    override var isFlipped: Bool { true }

    func stopEffectsTimer() {
        effectsTimer?.invalidate()
        effectsTimer = nil
    }

    private func ensureEffectsTimer() {
        guard effectsTimer == nil else { return }
        effectsTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.laserStrokes.removeAll { if let t = $0.releasedAt { return now - t > 1.15 }; return false }
            self.clickRipples.removeAll { now - $0.startedAt > 0.45 }
            if !self.keystrokeTokens.isEmpty && now > self.keystrokeUntil {
                self.keystrokeTokens = []
            }
            if self.laserStrokes.isEmpty && self.activeLaser == nil && self.clickRipples.isEmpty && self.keystrokeTokens.isEmpty {
                self.stopEffectsTimer()
            }
            self.needsDisplay = true
        }
    }

    func addClickRipple(at pt: CGPoint, isRightClick: Bool) {
        let col = isRightClick ? NSColor.systemBlue : NSColor.systemYellow
        clickRipples.append(ClickRipple(center: pt, color: col, startedAt: ProcessInfo.processInfo.systemUptime))
        ensureEffectsTimer()
        needsDisplay = true
    }

    func showKeystroke(_ tokens: [String]) {
        let now = ProcessInfo.processInfo.systemUptime
        keystrokeTokens = tokens
        keystrokeShownAt = now
        keystrokeUntil = now + 1.45
        ensureEffectsTimer()
        needsDisplay = true
    }

    func clearKeystroke() {
        keystrokeTokens = []
        needsDisplay = true
    }

    func clear() {
        annotations.removeAll()
        draft = nil
        laserStrokes.removeAll()
        activeLaser = nil
        nextStepNumber = 1
        needsDisplay = true
    }

    func resetSteps() {
        nextStepNumber = 1
    }

    func undoLast() {
        guard let removed = annotations.popLast() else { return }
        if removed.kind == .stepCounter {
            let maxStep = annotations.filter { $0.kind == .stepCounter }.map(\.stepNumber).max() ?? 0
            nextStepNumber = maxStep + 1
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard tool != .none else { return }
        let pt = convert(event.locationInWindow, from: nil)
        startPt = pt

        if tool == .laser {
            activeLaser = LaserStroke(points: [pt], color: drawColor, releasedAt: nil)
            ensureEffectsTimer()
            needsDisplay = true
            return
        }

        if tool == .stepCounter {
            let r = CGRect(x: pt.x - 18, y: pt.y - 18, width: 36, height: 36)
            let step = ZappAnnotation(
                kind: .stepCounter,
                rect: r,
                strokeColor: CodableColor(nsColor: drawColor),
                stepNumber: nextStepNumber
            )
            nextStepNumber += 1
            annotations.append(step)
            needsDisplay = true
            NotificationCenter.default.post(name: .zappRecordingStateChanged, object: nil)
            return
        }

        let col = CodableColor(nsColor: drawColor)
        switch tool {
        case .arrow:
            draft = ZappAnnotation(kind: .arrow, startPoint: pt, endPoint: pt, strokeColor: col, strokeWidth: 5.0)
        case .rectangle:
            draft = ZappAnnotation(kind: .rectangle, rect: CGRect(origin: pt, size: .zero), strokeColor: col, strokeWidth: 4.5, cornerRadius: 8)
        case .oval:
            draft = ZappAnnotation(kind: .oval, rect: CGRect(origin: pt, size: .zero), strokeColor: col, strokeWidth: 4.5)
        case .pen:
            draft = ZappAnnotation(kind: .pen, points: [pt], strokeColor: col, strokeWidth: 4.5)
        case .highlighter:
            draft = ZappAnnotation(kind: .highlighter, points: [pt], strokeColor: col, strokeWidth: 7.0)
        case .spotlight:
            draft = ZappAnnotation(kind: .spotlight, rect: CGRect(origin: pt, size: .zero), cornerRadius: 14, spotlightDimLevel: 6)
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if activeLaser != nil {
            activeLaser?.points.append(pt)
            needsDisplay = true
            return
        }
        guard var d = draft else { return }
        let shift = event.modifierFlags.contains(.shift)
        switch d.kind {
        case .arrow:
            if shift {
                let dx = pt.x - startPt.x
                let dy = pt.y - startPt.y
                let dist = hypot(dx, dy)
                if dist > 2 {
                    let snapped = round(atan2(dy, dx) / (.pi / 4)) * (.pi / 4)
                    d.endPoint = CGPoint(x: startPt.x + cos(snapped) * dist, y: startPt.y + sin(snapped) * dist)
                }
            } else {
                d.endPoint = pt
            }
        case .highlighter:
            if shift {
                let dx = abs(pt.x - startPt.x), dy = abs(pt.y - startPt.y)
                let end = dx >= dy ? CGPoint(x: pt.x, y: startPt.y) : CGPoint(x: startPt.x, y: pt.y)
                d.points = [startPt, end]
            } else {
                d.points.append(pt)
            }
        case .pen:
            d.points.append(pt)
        default:
            var dx = pt.x - startPt.x
            var dy = pt.y - startPt.y
            if shift {
                let side = max(abs(dx), abs(dy))
                dx = dx >= 0 ? side : -side
                dy = dy >= 0 ? side : -side
            }
            let endPt = CGPoint(x: startPt.x + dx, y: startPt.y + dy)
            d.rect = CGRect(
                x: min(startPt.x, endPt.x),
                y: min(startPt.y, endPt.y),
                width: abs(endPt.x - startPt.x),
                height: abs(endPt.y - startPt.y)
            )
        }
        draft = d
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if var l = activeLaser {
            l.releasedAt = ProcessInfo.processInfo.systemUptime
            laserStrokes.append(l)
            activeLaser = nil
            ensureEffectsTimer()
            needsDisplay = true
            return
        }
        if let d = draft {
            annotations.append(d)
            draft = nil
            needsDisplay = true
            NotificationCenter.default.post(name: .zappRecordingStateChanged, object: nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ordered = annotations.sorted { $0.zBucket < $1.zBucket }
        for ann in ordered {
            BackdropRenderer.drawAnnotation(ann, in: ctx, baseImage: nil, imageOrigin: .zero, canvasSize: bounds.size)
        }
        if let d = draft {
            BackdropRenderer.drawAnnotation(d, in: ctx, baseImage: nil, imageOrigin: .zero, canvasSize: bounds.size)
        }

        let now = ProcessInfo.processInfo.systemUptime
        // Glowing fading laser trails
        for stroke in laserStrokes + (activeLaser.map { [$0] } ?? []) {
            guard stroke.points.count >= 2 else { continue }
            let fade: CGFloat = if let rel = stroke.releasedAt {
                max(0, 1.0 - CGFloat((now - rel) / 1.15))
            } else { 1.0 }
            ctx.saveGState()
            let path = CGMutablePath()
            path.move(to: stroke.points[0])
            for p in stroke.points.dropFirst() { path.addLine(to: p) }
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(stroke.color.withAlphaComponent(0.35 * fade).cgColor)
            ctx.setLineWidth(12)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95 * fade).cgColor)
            ctx.setLineWidth(4.5)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Subtle animated click highlight rings
        for r in clickRipples {
            let t = CGFloat(min(1.0, max(0.0, (now - r.startedAt) / 0.45)))
            let radius = 8 + 26 * t
            let alpha = (1.0 - t) * 0.78
            ctx.saveGState()
            ctx.setStrokeColor(r.color.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(3.0 * (1.0 - t * 0.5))
            ctx.strokeEllipse(in: CGRect(x: r.center.x - radius, y: r.center.y - radius, width: radius * 2, height: radius * 2))
            ctx.restoreGState()
        }

        // Large beveled keycap HUD dock (bottom-center of recorded region)
        if !keystrokeTokens.isEmpty {
            let fade = CGFloat(min(1.0, max(0.0, (keystrokeUntil - now) / 0.30)))
            let popProgress = CGFloat(min(1.0, max(0.0, (now - keystrokeShownAt) / 0.08)))
            let popScale = 0.92 + 0.08 * (1.0 - pow(1.0 - popProgress, 2))
            let sizeMetrics = AppSettings.shared.recordKeystrokeSize
            KeystrokeHUDRenderer.drawKeycaps(
                tokens: keystrokeTokens,
                in: ctx,
                bounds: bounds,
                sizeMetrics: sizeMetrics,
                fade: fade,
                popScale: popScale
            )
        }
    }
}

// MARK: - 3-2-1 Countdown Overlay

@MainActor
private final class RecordingCountdownOverlay: NSWindow {
    private var cancelled = false
    private var keyMonitor: Any?
    private let countLabel = NSTextField(labelWithString: "3")

    init(screen: NSScreen, regionRect: CGRect) {
        let boxSize: CGFloat = 148
        let visible = screen.visibleFrame
        let rawMidX = screen.frame.minX + regionRect.midX
        let rawMidY = screen.frame.maxY - regionRect.midY
        let cx = min(max(visible.minX + boxSize / 2 + 12, rawMidX), visible.maxX - boxSize / 2 - 12)
        let cy = min(max(visible.minY + boxSize / 2 + 12, rawMidY), visible.maxY - boxSize / 2 - 12)
        let rect = NSRect(x: cx - boxSize / 2, y: cy - boxSize / 2, width: boxSize, height: boxSize)

        super.init(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        self.isReleasedWhenClosed = false
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .screenSaver
        self.ignoresMouseEvents = false
        self.hasShadow = true

        let vfx = NSVisualEffectView(frame: NSRect(origin: .zero, size: rect.size))
        vfx.material = .hudWindow
        vfx.state = .active
        vfx.wantsLayer = true
        vfx.layer?.cornerRadius = 26
        vfx.layer?.borderWidth = 1
        vfx.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        countLabel.font = .monospacedDigitSystemFont(ofSize: 64, weight: .bold)
        countLabel.textColor = .white
        countLabel.alignment = .center
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        let escLabel = NSTextField(labelWithString: "Esc to cancel")
        escLabel.font = .systemFont(ofSize: 11, weight: .medium)
        escLabel.textColor = NSColor.white.withAlphaComponent(0.7)
        escLabel.alignment = .center
        escLabel.translatesAutoresizingMaskIntoConstraints = false

        vfx.addSubview(countLabel)
        vfx.addSubview(escLabel)
        NSLayoutConstraint.activate([
            countLabel.centerXAnchor.constraint(equalTo: vfx.centerXAnchor),
            countLabel.centerYAnchor.constraint(equalTo: vfx.centerYAnchor, constant: -8),
            escLabel.centerXAnchor.constraint(equalTo: vfx.centerXAnchor),
            escLabel.bottomAnchor.constraint(equalTo: vfx.bottomAnchor, constant: -14)
        ])

        self.contentView = vfx
        self.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancel()
                return nil
            }
            return event
        }
    }

    func cancel() {
        cancelled = true
        cleanupMonitor()
        close()
    }

    private func cleanupMonitor() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    func runCountdown() async -> Bool {
        self.orderFrontRegardless()
        for digit in ["3", "2", "1"] {
            if cancelled {
                cleanupMonitor()
                close()
                return false
            }
            countLabel.stringValue = digit
            try? await Task.sleep(nanoseconds: 720_000_000)
        }
        let ok = !cancelled
        cleanupMonitor()
        close()
        return ok
    }
}

// MARK: - Floating Recording Control HUD (Excluded from Video)

final class RecordingHUDViewModel: ObservableObject {
    @Published var isPaused = false
    @Published var isMicMuted = false
    @Published var hasMic = false
    @Published var activeTool: RecordingDrawTool = .none
    @Published var isDrawDrawerOpen = false
    @Published var drawColor: NSColor = .systemRed
    @Published var hasDrawings = false
    @Published var nextStepNumber = 1
    @Published var isCamOn = false
    @Published var showClicks = true
    @Published var showKeys = false
    @Published var showKeySound = true
    @Published var elapsedSeconds = 0
    @Published var isExpanded = true
    @Published var isHovered = false

    var isDragging = false
    var autoCollapseDelay: TimeInterval = 3.0
    var onLayoutChange: (() -> Void)?

    private weak var recorder: ScreenRecorder?
    private var observer: Any?
    private var settingsObserver: Any?
    private var collapseWorkItem: DispatchWorkItem?

    init(recorder: ScreenRecorder) {
        self.recorder = recorder
        sync()
        observer = NotificationCenter.default.addObserver(
            forName: .zappRecordingStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sync()
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .zappSettingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sync()
        }
        // Automatically contract to compact Zapp Thunder indicator 3 seconds after recording starts
        scheduleAutoCollapse(after: autoCollapseDelay)
    }

    deinit {
        collapseWorkItem?.cancel()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    func sync() {
        guard let r = recorder else { return }
        let keysSound = AppSettings.shared.recordKeystrokeSound
        let wasDrawOpen = isDrawDrawerOpen
        let layoutChanged = (isDrawDrawerOpen != r.isDrawDrawerOpen)
            || (activeTool != r.activeDrawTool)
            || (hasDrawings != r.hasDrawings)
            || (showKeys != r.showKeystrokeHUD)
        isPaused = r.isPaused
        isMicMuted = r.isMicMuted
        hasMic = r.hasMicActive
        activeTool = r.activeDrawTool
        isDrawDrawerOpen = r.isDrawDrawerOpen
        drawColor = r.activeDrawColor
        hasDrawings = r.hasDrawings
        nextStepNumber = r.nextStepNumber
        showClicks = r.showClickHighlight
        showKeys = r.showKeystrokeHUD
        showKeySound = keysSound
        isCamOn = MainActor.assumeIsolated { WebcamBubbleController.shared.isVisible }
        elapsedSeconds = r.elapsedSeconds

        if isDrawDrawerOpen {
            cancelAutoCollapse()
            if !isExpanded {
                isExpanded = true
            }
        } else if wasDrawOpen && !isHovered && !isDragging && isExpanded {
            scheduleAutoCollapse(after: autoCollapseDelay)
        }

        if layoutChanged {
            DispatchQueue.main.async { [weak self] in
                self?.onLayoutChange?()
            }
        }
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        if hovered {
            cancelAutoCollapse()
        } else if isExpanded && !isDragging && !isDrawDrawerOpen {
            scheduleAutoCollapse(after: autoCollapseDelay)
        }
    }

    func expandFromUserAction() {
        cancelAutoCollapse()
        if !isExpanded {
            isExpanded = true
            DispatchQueue.main.async { [weak self] in
                self?.onLayoutChange?()
            }
        }
        if !isHovered && !isDragging && !isDrawDrawerOpen {
            scheduleAutoCollapse(after: autoCollapseDelay)
        }
    }

    func collapseNow() {
        cancelAutoCollapse()
        guard !isDrawDrawerOpen, isExpanded else { return }
        isExpanded = false
        DispatchQueue.main.async { [weak self] in
            self?.onLayoutChange?()
        }
    }

    func scheduleAutoCollapse(after delay: TimeInterval = 3.0) {
        collapseWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.isExpanded, !self.isHovered, !self.isDragging, !self.isDrawDrawerOpen else { return }
            self.isExpanded = false
            DispatchQueue.main.async { [weak self] in
                self?.onLayoutChange?()
            }
        }
        collapseWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancelAutoCollapse() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
    }

    func togglePause() { recorder?.togglePause() }
    func toggleMicMute() { recorder?.toggleMicMute() }
    func toggleQuickDraw() { recorder?.toggleQuickDraw() }
    func selectTool(_ t: RecordingDrawTool) { recorder?.setDrawTool(t) }
    func selectColor(_ c: NSColor) { recorder?.setDrawColor(c) }
    func undoLast() { recorder?.undoLastDrawing() }
    func resetSteps() { recorder?.resetDrawStepCounter() }
    func clearDrawings() { recorder?.clearDrawings() }
    func toggleClicks() { recorder?.toggleClickHighlight() }
    func toggleKeys() { recorder?.toggleKeystrokeHUD() }
    func toggleKeySound() { recorder?.toggleKeystrokeSound() }
    func toggleWebcam() { recorder?.toggleWebcamBubble() }
    func stop() { recorder?.stopRecording() }
}

struct RecordingControlHUDContent: View {
    @ObservedObject var vm: RecordingHUDViewModel

    private let palette: [(name: String, color: NSColor)] = [
        ("Red", .systemRed),
        ("Yellow", .systemYellow),
        ("Green", .systemGreen),
        ("Blue", .systemBlue),
        ("White", .white)
    ]

    private var timeText: String {
        let m = vm.elapsedSeconds / 60
        let s = vm.elapsedSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        Group {
            if !vm.isExpanded {
                collapsedThunderBadge
            } else {
                expandedControlBar
            }
        }
        .padding(4)
    }

    private var collapsedThunderBadge: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                Circle()
                    .fill(.ultraThickMaterial)
                    .frame(width: 48, height: 48)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                vm.isPaused
                                    ? Color.orange.opacity(0.65)
                                    : Color.red.opacity(0.60),
                                lineWidth: 1.5
                            )
                    )

                Image(systemName: "bolt.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: vm.isPaused
                                ? [Color.orange.opacity(0.95), Color.yellow.opacity(0.85)]
                                : [Color.white, Color(nsColor: .systemYellow).opacity(0.92)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: (vm.isPaused ? Color.orange : Color.red).opacity(0.35), radius: 4, y: 1)
            }

            // Live status indicator on Thunder corner: Red dot while recording, Orange Pause badge when paused
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.85))
                    .frame(width: 18, height: 18)

                if vm.isPaused {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 14, height: 14)
                    Image(systemName: "pause.fill")
                        .font(.system(size: 7.5, weight: .black))
                        .foregroundColor(.white)
                } else {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 12, height: 12)
                }
            }
            .offset(x: 2, y: -2)
        }
        .frame(width: 52, height: 52)
        .scaleEffect(vm.isHovered ? 1.05 : 1.0)
        .animation(.easeOut(duration: 0.14), value: vm.isHovered)
        .contentShape(Circle())
        .help(vm.isPaused
            ? "Recording Paused — Click to expand controls, drag to move anywhere"
            : "Recording Active — Click to expand controls, drag to move anywhere")
    }

    private var expandedControlBar: some View {
        VStack(spacing: 6) {
            // Optional Expanded Screen Annotation Bar (shapes, steps 1-2-3, highlighter, focus, colors, undo)
            if vm.isDrawDrawerOpen {
                HStack(spacing: 5) {
                    ForEach(RecordingDrawTool.allCases, id: \.self) { tool in
                        let selected = (vm.activeTool == tool)
                        Button {
                            vm.selectTool(tool)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: tool.symbolName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                if tool == .stepCounter {
                                    Text("#\(vm.nextStepNumber)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                }
                            }
                            .foregroundColor(selected ? .white : .primary)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.08))
                            )
                        }
                        .buttonStyle(.plain)
                        .help(tool.rawValue)
                    }

                    Divider().frame(height: 15).padding(.horizontal, 2)

                    ForEach(palette, id: \.name) { item in
                        let isSel = (vm.drawColor == item.color)
                        Button {
                            vm.selectColor(item.color)
                        } label: {
                            Circle()
                                .fill(Color(nsColor: item.color))
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .strokeBorder(isSel ? Color.white : Color.primary.opacity(0.25), lineWidth: isSel ? 2 : 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(item.name) ink")
                    }

                    Divider().frame(height: 15).padding(.horizontal, 2)

                    if vm.activeTool == .stepCounter && vm.nextStepNumber > 1 {
                        hudIconButton(symbol: "arrow.counterclockwise", help: "Reset Step Counter to #1", tint: .secondary, active: false) {
                            vm.resetSteps()
                        }
                    }

                    hudIconButton(symbol: "arrow.uturn.backward", help: "Undo Last Annotation", tint: vm.hasDrawings ? .primary : .secondary.opacity(0.45), active: false) {
                        vm.undoLast()
                    }
                    .disabled(!vm.hasDrawings)

                    hudIconButton(symbol: "trash", help: "Clear All Screen Annotations", tint: vm.hasDrawings ? .red : .secondary.opacity(0.45), active: false) {
                        vm.clearDrawings()
                    }
                    .disabled(!vm.hasDrawings)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.ultraThickMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        )
                )
            }

            // Main Compact Recording Bar
            HStack(spacing: 8) {
                Button {
                    vm.collapseNow()
                } label: {
                    HStack(spacing: 5) {
                        ZStack {
                            Circle()
                                .fill(vm.isPaused ? Color.orange.opacity(0.20) : Color.red.opacity(0.18))
                                .frame(width: 22, height: 22)
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(vm.isPaused ? .orange : .red)
                        }
                        Text(timeText)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.primary)
                            .frame(minWidth: 42, alignment: .leading)
                    }
                }
                .buttonStyle(.plain)
                .help("Drag pill anywhere, or click to contract to Zapp icon")

                Divider().frame(height: 16)

                hudIconButton(
                    symbol: vm.isPaused ? "play.fill" : "pause.fill",
                    help: vm.isPaused ? "Resume Recording" : "Pause Recording",
                    tint: vm.isPaused ? .orange : .primary,
                    active: vm.isPaused
                ) {
                    vm.togglePause()
                }

                if vm.hasMic {
                    hudIconButton(
                        symbol: vm.isMicMuted ? "mic.slash.fill" : "mic.fill",
                        help: vm.isMicMuted ? "Unmute Microphone" : "Mute Microphone",
                        tint: vm.isMicMuted ? .red : .primary,
                        active: vm.isMicMuted
                    ) {
                        vm.toggleMicMute()
                    }
                }

                hudIconButton(
                    symbol: vm.isDrawDrawerOpen ? "pencil.and.outline" : "pencil.tip.crop.circle",
                    help: vm.isDrawDrawerOpen ? "Hide Live Draw & Shapes Bar" : "Live Laser, Shapes, Arrows, Steps & Draw Tools",
                    tint: vm.isDrawDrawerOpen ? .accentColor : .primary,
                    active: vm.isDrawDrawerOpen
                ) {
                    vm.toggleQuickDraw()
                }

                hudIconButton(
                    symbol: "cursorarrow.click.2",
                    help: vm.showClicks ? "Hide Click Highlights" : "Highlight Mouse Clicks",
                    tint: vm.showClicks ? .accentColor : .primary,
                    active: vm.showClicks
                ) {
                    vm.toggleClicks()
                }

                hudIconButton(
                    symbol: "keyboard",
                    help: vm.showKeys ? "Hide Keystroke Buttons" : "Show Pressed Keyboard Buttons",
                    tint: vm.showKeys ? .accentColor : .primary,
                    active: vm.showKeys
                ) {
                    vm.toggleKeys()
                }

                if vm.showKeys {
                    hudIconButton(
                        symbol: vm.showKeySound ? "speaker.wave.1.fill" : "speaker.slash",
                        help: vm.showKeySound ? "Mute Keystroke Sound Effect" : "Enable Keystroke Sound Effect",
                        tint: vm.showKeySound ? .accentColor : .secondary,
                        active: vm.showKeySound
                    ) {
                        vm.toggleKeySound()
                    }
                }

                hudIconButton(
                    symbol: vm.isCamOn ? "video.fill" : "video",
                    help: vm.isCamOn ? "Hide Face Cam" : "Show Face Cam",
                    tint: vm.isCamOn ? .accentColor : .primary,
                    active: vm.isCamOn
                ) {
                    vm.toggleWebcam()
                }

                Button(action: { vm.stop() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("Stop")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.red))
                }
                .buttonStyle(.plain)
                .help("Stop Recording (⌘⇧R)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(.ultraThickMaterial)
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                    )
            )
        }
    }

    private func hudIconButton(
        symbol: String,
        help: String,
        tint: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(tint)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(active ? tint.opacity(0.16) : Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

final class RecordingControlHUDPanel: NSPanel {
    let viewModel: RecordingHUDViewModel
    private let hosting: NSHostingView<RecordingControlHUDContent>
    private var hoverTimer: Timer?
    private var userAnchorCenter: NSPoint
    private var pendingMouseDown: NSEvent?
    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var isDraggingWindow = false

    init(recorder: ScreenRecorder, screen: NSScreen, regionRect: CGRect) {
        let vm = RecordingHUDViewModel(recorder: recorder)
        self.viewModel = vm
        let hostingView = NSHostingView(rootView: RecordingControlHUDContent(vm: vm))
        self.hosting = hostingView
        let fit = hostingView.fittingSize
        let width = max(290, fit.width)
        let height = max(46, fit.height)

        let visible = screen.visibleFrame
        let appKitRegionBottom = screen.frame.maxY - regionRect.maxY
        let targetY: CGFloat
        if appKitRegionBottom - height - 16 >= visible.minY {
            targetY = appKitRegionBottom - height - 14
        } else {
            targetY = visible.minY + 18
        }
        let targetX = min(
            max(visible.minX + 16, screen.frame.minX + regionRect.midX - width / 2),
            visible.maxX - width - 16
        )

        let rect = NSRect(x: targetX, y: targetY, width: width, height: height)
        self.userAnchorCenter = NSPoint(x: rect.midX, y: rect.midY)

        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isReleasedWhenClosed = false
        self.isFloatingPanel = true
        self.level = .statusBar
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        // Handle dragging reliably inside sendEvent(_:) so buttons & collapsed orb drag cleanly anywhere
        self.isMovableByWindowBackground = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.contentView = hostingView

        vm.onLayoutChange = { [weak self] in
            self?.relayoutPreservingAnchor()
        }

        // Poll mouse location cleanly at 5Hz so hover stays rock-solid even on nonactivating panel resizes
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.updateHoverState()
        }
    }

    deinit {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    override func close() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pendingMouseDown = event
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = frame.origin
            isDraggingWindow = false
            return

        case .leftMouseDragged:
            let cur = NSEvent.mouseLocation
            let dx = cur.x - dragStartMouse.x
            let dy = cur.y - dragStartMouse.y
            if !isDraggingWindow && hypot(dx, dy) > 4.0 {
                isDraggingWindow = true
                pendingMouseDown = nil
                viewModel.isDragging = true
                viewModel.cancelAutoCollapse()
            }
            if isDraggingWindow {
                let rawOrigin = NSPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy)
                let clamped = clampOriginToScreen(rawOrigin, windowSize: frame.size, referencePoint: cur)
                setFrameOrigin(clamped)
                userAnchorCenter = NSPoint(x: frame.midX, y: frame.midY)
            }
            return

        case .leftMouseUp:
            if isDraggingWindow {
                isDraggingWindow = false
                viewModel.isDragging = false
                updateHoverState()
                return
            }
            if !viewModel.isExpanded {
                pendingMouseDown = nil
                viewModel.expandFromUserAction()
                updateHoverState()
                return
            }
            if let down = pendingMouseDown {
                pendingMouseDown = nil
                super.sendEvent(down)
            }
            super.sendEvent(event)
            return

        default:
            super.sendEvent(event)
        }
    }

    func updateHoverState(mousePoint: NSPoint? = nil) {
        let mouse = mousePoint ?? NSEvent.mouseLocation
        let hitRect = frame.insetBy(dx: -8, dy: -8)
        let inside = isDraggingWindow || hitRect.contains(mouse)
        viewModel.setHovered(inside)
    }

    func relayoutPreservingAnchor() {
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        let fit = hosting.fittingSize
        let newW: CGFloat
        let newH: CGFloat
        if viewModel.isExpanded {
            newW = max(290, fit.width)
            newH = max(46, fit.height)
        } else {
            newW = max(56, fit.width)
            newH = max(56, fit.height)
        }

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(userAnchorCenter) })
            ?? screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? frame
        let rawOrigin = NSPoint(x: userAnchorCenter.x - newW / 2, y: userAnchorCenter.y - newH / 2)
        let x = min(max(visible.minX + 12, rawOrigin.x), visible.maxX - newW - 12)
        let y = min(max(visible.minY + 12, rawOrigin.y), visible.maxY - newH - 12)
        setFrame(NSRect(x: x, y: y, width: newW, height: newH), display: true)
    }

    private func clampOriginToScreen(_ origin: NSPoint, windowSize: NSSize, referencePoint: NSPoint) -> NSPoint {
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(referencePoint) })
            ?? screen
            ?? NSScreen.main
        guard let visible = activeScreen?.visibleFrame else { return origin }
        let x = min(max(visible.minX + 8, origin.x), visible.maxX - windowSize.width - 8)
        let y = min(max(visible.minY + 8, origin.y), visible.maxY - windowSize.height - 8)
        return NSPoint(x: x, y: y)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Keystroke HUD Renderer & Tactile Keycap Sound Synthesizer

enum KeystrokeHUDRenderer {
    static func drawKeycaps(
        tokens: [String],
        in ctx: CGContext,
        bounds: CGRect,
        sizeMetrics: KeystrokeHUDSize,
        fade: CGFloat,
        popScale: CGFloat
    ) {
        guard !tokens.isEmpty, fade > 0.005 else { return }
        let baseFont = NSFont.systemFont(ofSize: sizeMetrics.fontSize, weight: .bold)
        let capFont = baseFont.fontDescriptor.withDesign(.rounded).flatMap {
            NSFont(descriptor: $0, size: sizeMetrics.fontSize)
        } ?? baseFont
        let modSet: Set<String> = ["⌘", "⇧", "⌥", "⌃"]

        var capWidths: [CGFloat] = []
        var attrsList: [NSAttributedString] = []
        capWidths.reserveCapacity(tokens.count)
        attrsList.reserveCapacity(tokens.count)

        let capH = sizeMetrics.capHeight
        for tok in tokens {
            let isMod = modSet.contains(tok)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: capFont,
                .foregroundColor: (isMod ? NSColor(srgbRed: 0.78, green: 0.89, blue: 1.0, alpha: fade) : NSColor.white.withAlphaComponent(fade))
            ]
            let attr = NSAttributedString(string: tok, attributes: attrs)
            let sz = attr.size()
            let w = max(capH, ceil(sz.width) + sizeMetrics.horizontalPadding * 2)
            capWidths.append(w)
            attrsList.append(attr)
        }

        let gap = sizeMetrics.capGap
        let pad = sizeMetrics.containerPadding
        let rowW = capWidths.reduce(0, +) + gap * CGFloat(max(0, tokens.count - 1))
        let dockW = rowW + pad * 2
        let dockH = capH + pad * 2

        let fitScale = min(1.0, max(0.55, (bounds.width - 36) / max(1, dockW))) * popScale
        let centerX = bounds.midX
        let bottomMargin: CGFloat = min(84, max(28, bounds.height * 0.075))
        let centerY = max(dockH / 2 + 18, bounds.height - bottomMargin - dockH / 2)

        ctx.saveGState()
        ctx.translateBy(x: centerX, y: centerY)
        ctx.scaleBy(x: fitScale, y: fitScale)

        let dockRect = CGRect(x: -dockW / 2, y: -dockH / 2, width: dockW, height: dockH)
        let cornerR = sizeMetrics.capHeight * 0.30
        let capCornerR = sizeMetrics.capHeight * 0.21
        let dockPath = CGPath(roundedRect: dockRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        // Subtle outer drop shadow + frosted obsidian container
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 18, color: NSColor.black.withAlphaComponent(0.45 * fade).cgColor)
        ctx.setFillColor(NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 0.84 * fade).cgColor)
        ctx.addPath(dockPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16 * fade).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(dockPath)
        ctx.strokePath()

        var curX = dockRect.minX + pad
        let capY = dockRect.minY + pad
        let lipH: CGFloat = 4.0
        let cs = CGColorSpaceCreateDeviceRGB()

        for i in tokens.indices {
            let w = capWidths[i]
            let tok = tokens[i]
            let isMod = modSet.contains(tok)
            let capRect = CGRect(x: curX, y: capY, width: w, height: capH)
            let capPath = CGPath(roundedRect: capRect, cornerWidth: capCornerR, cornerHeight: capCornerR, transform: nil)

            // Bottom bevel base (in flipped AppKit coords, bottom edge is maxY)
            ctx.saveGState()
            ctx.setFillColor((isMod ? NSColor(srgbRed: 0.08, green: 0.13, blue: 0.24, alpha: 0.96 * fade) : NSColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 0.96 * fade)).cgColor)
            ctx.addPath(capPath)
            ctx.fillPath()
            ctx.restoreGState()

            // Upper keycap face gradient
            let faceRect = CGRect(x: capRect.minX, y: capRect.minY, width: capRect.width, height: capRect.height - lipH)
            let facePath = CGPath(roundedRect: faceRect, cornerWidth: max(6, capCornerR - 1), cornerHeight: max(6, capCornerR - 1), transform: nil)
            let topColor: NSColor = isMod
                ? NSColor(srgbRed: 0.18, green: 0.27, blue: 0.45, alpha: 0.96 * fade)
                : NSColor(srgbRed: 0.25, green: 0.26, blue: 0.30, alpha: 0.96 * fade)
            let botColor: NSColor = isMod
                ? NSColor(srgbRed: 0.12, green: 0.19, blue: 0.33, alpha: 0.96 * fade)
                : NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 0.96 * fade)

            if let grad = CGGradient(colorsSpace: cs, colors: [topColor.cgColor, botColor.cgColor] as CFArray, locations: [0, 1]) {
                ctx.saveGState()
                ctx.addPath(facePath)
                ctx.clip()
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: faceRect.minY), end: CGPoint(x: 0, y: faceRect.maxY), options: [])
                ctx.restoreGState()
            }

            // Crisp outer keycap rim
            ctx.saveGState()
            ctx.setStrokeColor((isMod ? NSColor(srgbRed: 0.46, green: 0.68, blue: 1.0, alpha: 0.45 * fade) : NSColor.white.withAlphaComponent(0.24 * fade)).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(capPath)
            ctx.strokePath()
            ctx.restoreGState()

            // Centered keycap glyph
            let attr = attrsList[i]
            let sz = attr.size()
            let drawPt = NSPoint(
                x: faceRect.minX + (faceRect.width - sz.width) / 2,
                y: faceRect.minY + (faceRect.height - sz.height) / 2
            )
            attr.draw(at: drawPt)

            curX += w + gap
        }

        ctx.restoreGState()
    }
}

final class KeystrokeSoundPlayer {
    static let shared = KeystrokeSoundPlayer()

    private struct BankKey: Hashable {
        let style: KeystrokeSoundStyle
        let special: Bool
    }

    // Multiple pre-prepared polyphonic players per sample variation so fast typing overlaps cleanly
    private var pools: [BankKey: [[AVAudioPlayer]]] = [:]
    private var variationIndices: [BankKey: Int] = [:]
    private var slotIndices: [String: Int] = [:]

    private init() {}

    func play(style: KeystrokeSoundStyle, isSpecialKey: Bool = false) {
        let key = BankKey(style: style, special: isSpecialKey)
        let variations = getOrBuildVariations(for: key)
        guard !variations.isEmpty else { return }

        let vIdx = (variationIndices[key] ?? 0) % variations.count
        variationIndices[key] = vIdx + 1

        let slots = variations[vIdx]
        guard !slots.isEmpty else { return }
        let slotKey = "\(style.rawValue)_\(isSpecialKey)_\(vIdx)"
        let sIdx = (slotIndices[slotKey] ?? 0) % slots.count
        slotIndices[slotKey] = sIdx + 1

        let player = slots[sIdx]
        player.stop()
        player.currentTime = 0
        player.enableRate = true
        player.rate = Float.random(in: 0.97...1.03)
        player.volume = isSpecialKey ? 0.92 : 0.84
        player.play()
    }

    static func resourceNames(for style: KeystrokeSoundStyle, special: Bool) -> [String] {
        switch (style, special) {
        case (.iphone, false):
            return ["iphone_key_1", "iphone_key_2", "iphone_key_3"]
        case (.iphone, true):
            return ["iphone_mod_1", "iphone_mod_2"]
        case (.mechanicalThock, false):
            return ["mech_key_1", "mech_key_2", "mech_key_3"]
        case (.mechanicalThock, true):
            return ["mech_mod_1"]
        }
    }

    static func resolveSoundURL(named name: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: "wav") {
            return bundled
        }
        if let sub = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "Sounds") {
            return sub
        }
        let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Zapp/Resources/Sounds/\(name).wav")
        return FileManager.default.fileExists(atPath: devURL.path) ? devURL : nil
    }

    private func getOrBuildVariations(for key: BankKey) -> [[AVAudioPlayer]] {
        if let existing = pools[key] { return existing }
        let names = Self.resourceNames(for: key.style, special: key.special)
        var built: [[AVAudioPlayer]] = []
        for name in names {
            guard let url = Self.resolveSoundURL(named: name) else { continue }
            var slots: [AVAudioPlayer] = []
            for _ in 0..<5 {
                if let player = try? AVAudioPlayer(contentsOf: url) {
                    player.prepareToPlay()
                    slots.append(player)
                }
            }
            if !slots.isEmpty {
                built.append(slots)
            }
        }
        pools[key] = built
        return built
    }
}
