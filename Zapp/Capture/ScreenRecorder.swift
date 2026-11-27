import Cocoa
import ScreenCaptureKit
import AVFoundation
import CoreVideo
import AudioToolbox
import SwiftUI

enum RecordingDrawTool: String, CaseIterable {
    case none = "Cursor (Pass-through)"
    case arrow = "Draw Arrow"
    case rectangle = "Draw Rectangle"
    case oval = "Draw Oval"
    case pen = "Freehand Pen"
    case stepCounter = "Numbered Points (1, 2, 3…)"

    var symbolName: String {
        switch self {
        case .none: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .oval: return "circle"
        case .pen: return "pencil.tip"
        case .stepCounter: return "1.circle.fill"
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

    func startRecording(screen: NSScreen, regionRect: CGRect, completion: @escaping (URL?) -> Void) {
        self.onFinished = completion
        self.cancelledBeforeStart = false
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
        let base = ExportManager.expandFilenameTemplate(
            template: AppSettings.shared.filenameTemplate,
            sourceAppName: "Recording",
            width: Int(regionRect.width),
            height: Int(regionRect.height)
        )
        let ext = isGIFMode ? "gif" : "mp4"
        let url = folder.appendingPathComponent("\(base).\(ext)")
        try? FileManager.default.removeItem(at: url)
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

                let pixelW = max(16, (Int(regionRect.width * scale) / 2) * 2)
                let pixelH = max(16, (Int(regionRect.height * scale) / 2) * 2)

                let config = SCStreamConfiguration()
                config.sourceRect = regionRect
                config.width = pixelW
                config.height = pixelH
                config.minimumFrameInterval = CMTime(value: 1, timescale: isGIFMode ? 12 : 60)
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.queueDepth = 6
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
                        AVVideoCompressionPropertiesKey: [
                            AVVideoAverageBitRateKey: 8_000_000,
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
                        WebcamBubbleController.shared.show(near: regionRect, screen: targetScreen)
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
        setDrawTool(activeDrawTool == .none ? .pen : .none)
    }

    func toggleWebcamBubble() {
        MainActor.assumeIsolated {
            if WebcamBubbleController.shared.isVisible {
                WebcamBubbleController.shared.hide()
            } else {
                WebcamBubbleController.shared.show(near: currentRegionRect, screen: currentScreen)
            }
        }
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func setDrawTool(_ tool: RecordingDrawTool) {
        activeDrawTool = tool
        annotationOverlay?.setTool(tool)
        NotificationCenter.default.post(name: .zappRecordingStateChanged, object: self)
    }

    func clearDrawings() {
        annotationOverlay?.clearAll()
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
        overlay.orderFrontRegardless()
        annotationOverlay = overlay
    }
}

// MARK: - Live Screen Drawing Overlay Window (Captured into Recording)

private final class RecordingAnnotationOverlayWindow: NSWindow {
    private let drawView: RecordingOverlayDrawView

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

    func clearAll() {
        drawView.clear()
    }
}

private final class RecordingOverlayDrawView: NSView {
    var tool: RecordingDrawTool = .none
    private var annotations: [ZappAnnotation] = []
    private var draft: ZappAnnotation?
    private var startPt: CGPoint = .zero
    private var nextStepNumber = 1

    override var isFlipped: Bool { true }

    func clear() {
        annotations.removeAll()
        draft = nil
        nextStepNumber = 1
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard tool != .none else { return }
        let pt = convert(event.locationInWindow, from: nil)
        startPt = pt

        if tool == .stepCounter {
            let r = CGRect(x: pt.x - 16, y: pt.y - 16, width: 32, height: 32)
            let step = ZappAnnotation(
                kind: .stepCounter,
                rect: r,
                strokeColor: CodableColor(nsColor: .systemRed),
                stepNumber: nextStepNumber
            )
            nextStepNumber += 1
            annotations.append(step)
            needsDisplay = true
            return
        }

        let col = CodableColor(nsColor: .systemRed)
        switch tool {
        case .arrow:
            draft = ZappAnnotation(kind: .arrow, startPoint: pt, endPoint: pt, strokeColor: col, strokeWidth: 4.5)
        case .rectangle:
            draft = ZappAnnotation(kind: .rectangle, rect: CGRect(origin: pt, size: .zero), strokeColor: col, strokeWidth: 4.0)
        case .oval:
            draft = ZappAnnotation(kind: .oval, rect: CGRect(origin: pt, size: .zero), strokeColor: col, strokeWidth: 4.0)
        case .pen:
            draft = ZappAnnotation(kind: .pen, points: [pt], strokeColor: col, strokeWidth: 4.5)
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var d = draft else { return }
        let pt = convert(event.locationInWindow, from: nil)
        switch d.kind {
        case .arrow:
            d.endPoint = pt
        case .pen:
            d.points.append(pt)
        default:
            d.rect = CGRect(
                x: min(startPt.x, pt.x),
                y: min(startPt.y, pt.y),
                width: abs(pt.x - startPt.x),
                height: abs(pt.y - startPt.y)
            )
        }
        draft = d
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let d = draft {
            annotations.append(d)
            draft = nil
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for ann in annotations {
            BackdropRenderer.drawAnnotation(ann, in: ctx, baseImage: nil, imageOrigin: .zero, canvasSize: bounds.size)
        }
        if let d = draft {
            BackdropRenderer.drawAnnotation(d, in: ctx, baseImage: nil, imageOrigin: .zero, canvasSize: bounds.size)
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

private final class RecordingHUDViewModel: ObservableObject {
    @Published var isPaused = false
    @Published var isMicMuted = false
    @Published var hasMic = false
    @Published var isDrawing = false
    @Published var isCamOn = false
    @Published var elapsedSeconds = 0

    private weak var recorder: ScreenRecorder?
    private var observer: Any?

    init(recorder: ScreenRecorder) {
        self.recorder = recorder
        sync()
        observer = NotificationCenter.default.addObserver(
            forName: .zappRecordingStateChanged,
            object: recorder,
            queue: .main
        ) { [weak self] _ in
            self?.sync()
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func sync() {
        guard let r = recorder else { return }
        isPaused = r.isPaused
        isMicMuted = r.isMicMuted
        hasMic = r.hasMicActive
        isDrawing = (r.activeDrawTool != .none)
        isCamOn = MainActor.assumeIsolated { WebcamBubbleController.shared.isVisible }
        elapsedSeconds = r.elapsedSeconds
    }

    func togglePause() { recorder?.togglePause() }
    func toggleMicMute() { recorder?.toggleMicMute() }
    func toggleQuickDraw() { recorder?.toggleQuickDraw() }
    func clearDrawings() { recorder?.clearDrawings() }
    func toggleWebcam() { recorder?.toggleWebcamBubble() }
    func stop() { recorder?.stopRecording() }
}

private struct RecordingControlHUDContent: View {
    @ObservedObject var vm: RecordingHUDViewModel

    private var timeText: String {
        let m = vm.elapsedSeconds / 60
        let s = vm.elapsedSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(vm.isPaused ? Color.orange : Color.red)
                    .frame(width: 9, height: 9)
                Text(timeText)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.primary)
                    .frame(minWidth: 42, alignment: .leading)
            }
            .padding(.leading, 4)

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
                symbol: vm.isDrawing ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle",
                help: vm.isDrawing ? "Turn Off Screen Drawing" : "Quick Draw Pen",
                tint: vm.isDrawing ? .accentColor : .primary,
                active: vm.isDrawing
            ) {
                vm.toggleQuickDraw()
            }

            if vm.isDrawing {
                hudIconButton(
                    symbol: "trash",
                    help: "Clear Drawings",
                    tint: .secondary,
                    active: false
                ) {
                    vm.clearDrawings()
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
            .help("Stop Recording (⌥⇧R)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(.ultraThickMaterial)
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                )
        )
        .padding(4)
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

private final class RecordingControlHUDPanel: NSPanel {
    private let viewModel: RecordingHUDViewModel

    init(recorder: ScreenRecorder, screen: NSScreen, regionRect: CGRect) {
        self.viewModel = RecordingHUDViewModel(recorder: recorder)
        let hosting = NSHostingView(rootView: RecordingControlHUDContent(vm: viewModel))
        let fit = hosting.fittingSize
        let width = max(290, fit.width)
        let height = max(46, fit.height)

        let visible = screen.visibleFrame
        // Place below region if room, else at bottom-center of visible screen (never near notch)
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
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
