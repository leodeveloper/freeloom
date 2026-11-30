import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import CoreVideo
import Foundation
import Metal

public enum VideoCompositorError: Error, LocalizedError {
    case failedToCreateWriter(String)
    case failedToStartWriting(String)
    case missingPixelBufferPool

    public var errorDescription: String? {
        switch self {
        case .failedToCreateWriter(let msg): return "Failed to create MP4 writer: \(msg)"
        case .failedToStartWriting(let msg): return "Failed to start MP4 recording: \(msg)"
        case .missingPixelBufferPool: return "Pixel buffer pool unavailable."
        }
    }
}

public final class VideoCompositor: @unchecked Sendable {
    public let outputURL: URL
    public let outputSize: CGSize
    public let fps: Int

    private let ciContext: CIContext
    private let audioMixer: AudioMixer

    private let stateLock = NSLock()
    private var latestScreenBuffer: CVPixelBuffer?
    private var latestCameraBuffer: CVPixelBuffer?
    private var bubbleLayout: NormalizedBubbleLayout
    private var targetMode: CaptureMode
    private var transitionProgress: CGFloat
    private var mirrorCamera: Bool
    private var isPaused: Bool = false
    private var pauseStartHostTime: CMTime?
    private var totalPausedDuration: CMTime = .zero
    private var isActive: Bool = false

    private let renderQueue = DispatchQueue(label: "com.freeloom.compositor.render", qos: .userInteractive)
    private let writerQueue = DispatchQueue(label: "com.freeloom.compositor.writer", qos: .userInitiated)
    private var renderTimer: DispatchSourceTimer?

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?

    private var hasAudioTrack: Bool = false
    private var mixSystemWithMic: Bool = false
    private var hasMic: Bool = false
    private var hasSystemAudio: Bool = false

    private var sessionStarted: Bool = false
    private var sessionStartPTS: CMTime = .zero
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid
    private var lastAudioEndPTS: CMTime = .invalid
    private var micAnchorHostTime: CMTime = .invalid
    private var micAnchorSourcePTS: CMTime = .invalid
    private var sysAnchorHostTime: CMTime = .invalid
    private var sysAnchorSourcePTS: CMTime = .invalid
    private var lastMicWallTime: CFTimeInterval = 0
    private var sessionStartWallTime: CFTimeInterval = 0
    public private(set) var appendedAudioBuffersCount: Int = 0

    private var _onMicLevel: (@Sendable (Float) -> Void)?
    private var _onWriterError: (@Sendable (Error) -> Void)?

    public var onMicLevel: (@Sendable (Float) -> Void)? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _onMicLevel }
        set { stateLock.lock(); _onMicLevel = newValue; stateLock.unlock() }
    }

    public var onWriterError: (@Sendable (Error) -> Void)? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _onWriterError }
        set { stateLock.lock(); _onWriterError = newValue; stateLock.unlock() }
    }

    public init(
        outputURL: URL,
        outputSize: CGSize,
        fps: Int = 30,
        initialMode: CaptureMode = .screenAndCamera,
        initialLayout: NormalizedBubbleLayout = NormalizedBubbleLayout(),
        mirrorCamera: Bool = true,
        audioMixer: AudioMixer = AudioMixer()
    ) {
        self.outputURL = outputURL
        self.outputSize = Self.normalizedEvenSize(outputSize)
        self.fps = max(1, fps)
        self.targetMode = initialMode
        self.transitionProgress = (initialMode == .cameraOnly) ? 1.0 : 0.0
        self.bubbleLayout = initialLayout
        self.mirrorCamera = mirrorCamera
        self.audioMixer = audioMixer

        if let mtlDevice = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: mtlDevice, options: [
                .cacheIntermediates: false,
                .priorityRequestLow: false
            ])
        } else {
            self.ciContext = CIContext(options: [.cacheIntermediates: false])
        }
    }

    public static func recommendedOutputSize(forDisplaySize displaySize: CGSize) -> CGSize {
        let safeW = max(640, displaySize.width)
        let safeH = max(360, displaySize.height)
        let maxW: CGFloat = 1920
        let maxH: CGFloat = 1200
        let scale = min(1.0, min(maxW / safeW, maxH / safeH))
        return normalizedEvenSize(CGSize(width: safeW * scale, height: safeH * scale))
    }

    public static func normalizedEvenSize(_ size: CGSize) -> CGSize {
        let w = max(64, (Int(size.width.rounded()) / 2) * 2)
        let h = max(64, (Int(size.height.rounded()) / 2) * 2)
        return CGSize(width: w, height: h)
    }

    // MARK: - Live State Updates

    public func updateScreenFrame(_ pixelBuffer: CVPixelBuffer) {
        stateLock.lock()
        latestScreenBuffer = pixelBuffer
        stateLock.unlock()
    }

    public func updateCameraFrame(_ pixelBuffer: CVPixelBuffer) {
        stateLock.lock()
        latestCameraBuffer = pixelBuffer
        stateLock.unlock()
    }

    public func setMode(_ mode: CaptureMode, instant: Bool = false) {
        stateLock.lock()
        targetMode = mode
        if instant {
            transitionProgress = (mode == .cameraOnly) ? 1.0 : 0.0
        }
        stateLock.unlock()
    }

    public func setBubbleLayout(_ layout: NormalizedBubbleLayout) {
        stateLock.lock()
        bubbleLayout = layout
        stateLock.unlock()
    }

    public func setMirrorCamera(_ mirror: Bool) {
        stateLock.lock()
        mirrorCamera = mirror
        stateLock.unlock()
    }

    public func setPaused(_ paused: Bool, at hostTime: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        stateLock.lock()
        if paused && !isPaused {
            isPaused = true
            pauseStartHostTime = hostTime
        } else if !paused && isPaused {
            if let start = pauseStartHostTime {
                let delta = CMTimeSubtract(hostTime, start)
                if CMTimeCompare(delta, .zero) > 0 {
                    totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
                }
            }
            pauseStartHostTime = nil
            isPaused = false
            stateLock.unlock()
            writerQueue.async { [weak self] in
                self?.micAnchorHostTime = .invalid
                self?.micAnchorSourcePTS = .invalid
                self?.sysAnchorHostTime = .invalid
                self?.sysAnchorSourcePTS = .invalid
            }
            return
        }
        stateLock.unlock()
    }

    // MARK: - Recording Lifecycle

    public func startWriting(
        enableMicrophone: Bool,
        enableSystemAudio: Bool,
        startRenderLoop: Bool = true
    ) throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw VideoCompositorError.failedToCreateWriter(error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = true

        let width = Int(outputSize.width)
        let height = Int(outputSize.height)
        let bitRate = max(4_000_000, Int(Double(width * height) * 5.0))

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let poolAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: poolAttributes
        )

        guard writer.canAdd(vInput) else {
            throw VideoCompositorError.failedToCreateWriter("Cannot add H.264 video track.")
        }
        writer.add(vInput)

        let includeAudio = enableMicrophone || enableSystemAudio
        var aInput: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioMixer.sampleRate,
                AVNumberOfChannelsKey: AudioMixer.channels,
                AVEncoderBitRateKey: 192_000
            ]
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: audioSettings,
                sourceFormatHint: audioMixer.formatDescription
            )
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                aInput = input
            } else {
                throw VideoCompositorError.failedToCreateWriter("Cannot add AAC audio track.")
            }
        }

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "Unknown writer error"
            throw VideoCompositorError.failedToStartWriting(reason)
        }

        audioMixer.reset()

        writerQueue.sync {
            self.assetWriter = writer
            self.videoInput = vInput
            self.pixelBufferAdaptor = adaptor
            self.audioInput = aInput
            self.hasAudioTrack = (aInput != nil)
            self.hasMic = enableMicrophone
            self.hasSystemAudio = enableSystemAudio
            self.mixSystemWithMic = enableMicrophone && enableSystemAudio
            self.sessionStarted = false
            self.sessionStartPTS = .zero
            self.lastVideoPTS = .invalid
            self.lastAudioPTS = .invalid
            self.lastAudioEndPTS = .invalid
            self.micAnchorHostTime = .invalid
            self.micAnchorSourcePTS = .invalid
            self.sysAnchorHostTime = .invalid
            self.sysAnchorSourcePTS = .invalid
            self.lastMicWallTime = 0
            self.sessionStartWallTime = CFAbsoluteTimeGetCurrent()
            self.appendedAudioBuffersCount = 0
        }

        stateLock.lock()
        self.isPaused = false
        self.pauseStartHostTime = nil
        self.totalPausedDuration = .zero
        self.isActive = true
        stateLock.unlock()

        if startRenderLoop {
            let timer = DispatchSource.makeTimerSource(queue: renderQueue)
            let intervalNs = UInt64(1_000_000_000 / fps)
            timer.schedule(deadline: .now(), repeating: .nanoseconds(Int(intervalNs)), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in
                self?.tickRenderFrame()
            }
            self.renderTimer = timer
            timer.resume()
        }
    }

    /// Manually renders and appends a frame at a deterministic timestamp (used by tests or custom drivers).
    public func appendManualFrame(at pts: CMTime) -> Bool {
        renderAndAppendFrame(atAdjustedPTS: pts)
    }

    public func handleMicrophoneSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        stateLock.lock()
        let active = isActive
        let paused = isPaused
        let pausedOffset = totalPausedDuration
        let micEnabled = hasMic
        let mixSys = mixSystemWithMic
        let levelCallback = _onMicLevel
        stateLock.unlock()

        let micSamples = AudioMixer.extractInterleavedStereoFloat32(
            from: sampleBuffer,
            targetSampleRate: AudioMixer.sampleRate
        )
        guard !micSamples.isEmpty else { return }

        levelCallback?(AudioMixer.computeRMS(micSamples))

        guard active, !paused, micEnabled else { return }

        writerQueue.async { [weak self] in
            guard let self,
                  let writer = self.assetWriter,
                  let aInput = self.audioInput,
                  writer.status == .writing,
                  self.sessionStarted
            else {
                return
            }

            self.lastMicWallTime = CFAbsoluteTimeGetCurrent()

            if !self.micAnchorHostTime.isValid || !self.micAnchorSourcePTS.isValid {
                let nowAdjusted = CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), pausedOffset)
                var anchor = CMTimeMaximum(nowAdjusted, self.sessionStartPTS)
                if self.lastAudioEndPTS.isValid {
                    anchor = CMTimeMaximum(anchor, self.lastAudioEndPTS)
                }
                self.micAnchorHostTime = anchor
                self.micAnchorSourcePTS = rawPTS
            }

            let delta = CMTimeSubtract(rawPTS, self.micAnchorSourcePTS)
            var pts = CMTimeAdd(self.micAnchorHostTime, delta)
            if self.lastAudioPTS.isValid && CMTimeCompare(pts, self.lastAudioPTS) <= 0 {
                pts = CMTimeAdd(self.lastAudioPTS, CMTime(value: 1, timescale: CMTimeScale(AudioMixer.sampleRate)))
            }

            guard let mixedBuffer = self.audioMixer.makeMixedSampleBuffer(
                fromStereoMicSamples: micSamples,
                timestamp: pts,
                mixSystemAudio: mixSys
            ) else {
                return
            }

            if aInput.isReadyForMoreMediaData {
                if aInput.append(mixedBuffer) {
                    self.lastAudioPTS = pts
                    let frameCount = micSamples.count / Int(AudioMixer.channels)
                    let dur = CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(AudioMixer.sampleRate))
                    self.lastAudioEndPTS = CMTimeAdd(pts, dur)
                    self.appendedAudioBuffersCount += 1
                } else if let err = writer.error {
                    self.onWriterError?(err)
                }
            }
        }
    }

    public func handleSystemAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        stateLock.lock()
        let active = isActive
        let paused = isPaused
        let pausedOffset = totalPausedDuration
        let micEnabled = hasMic
        let sysEnabled = hasSystemAudio
        stateLock.unlock()

        guard active, !paused, sysEnabled else { return }

        let sysSamples = AudioMixer.extractInterleavedStereoFloat32(
            from: sampleBuffer,
            targetSampleRate: AudioMixer.sampleRate
        )
        guard !sysSamples.isEmpty else { return }

        writerQueue.async { [weak self] in
            guard let self,
                  let writer = self.assetWriter,
                  let aInput = self.audioInput,
                  writer.status == .writing,
                  self.sessionStarted
            else {
                return
            }

            // If microphone is active and delivering buffers recently, let mic drain systemAudioFIFO mixed in.
            // If microphone is disabled OR hasn't delivered audio for > 0.45s, emit system audio directly.
            let nowWall = CFAbsoluteTimeGetCurrent()
            let micRecentlyActive = micEnabled && (
                (self.lastMicWallTime > 0 && (nowWall - self.lastMicWallTime) < 0.45) ||
                (self.lastMicWallTime == 0 && (nowWall - self.sessionStartWallTime) < 0.45)
            )
            if micRecentlyActive {
                self.audioMixer.enqueueStereoSystemSamples(sysSamples)
                return
            }

            if !self.sysAnchorHostTime.isValid || !self.sysAnchorSourcePTS.isValid {
                let nowAdjusted = CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), pausedOffset)
                var anchor = CMTimeMaximum(nowAdjusted, self.sessionStartPTS)
                if self.lastAudioEndPTS.isValid {
                    anchor = CMTimeMaximum(anchor, self.lastAudioEndPTS)
                }
                self.sysAnchorHostTime = anchor
                self.sysAnchorSourcePTS = rawPTS
            }

            let delta = CMTimeSubtract(rawPTS, self.sysAnchorSourcePTS)
            var pts = CMTimeAdd(self.sysAnchorHostTime, delta)
            if self.lastAudioPTS.isValid && CMTimeCompare(pts, self.lastAudioPTS) <= 0 {
                pts = CMTimeAdd(self.lastAudioPTS, CMTime(value: 1, timescale: CMTimeScale(AudioMixer.sampleRate)))
            }

            guard let sysBuffer = self.audioMixer.makeSampleBufferFromStereo(sysSamples, timestamp: pts) else {
                return
            }

            if aInput.isReadyForMoreMediaData {
                if aInput.append(sysBuffer) {
                    self.lastAudioPTS = pts
                    let frameCount = sysSamples.count / Int(AudioMixer.channels)
                    let dur = CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(AudioMixer.sampleRate))
                    self.lastAudioEndPTS = CMTimeAdd(pts, dur)
                    self.appendedAudioBuffersCount += 1
                } else if let err = writer.error {
                    self.onWriterError?(err)
                }
            }
        }
    }

    public func appendManualAudioBuffer(_ sampleBuffer: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        enqueueAudioSampleBuffer(sampleBuffer, pts: pts)
    }

    private func deactivateRenderLoop() {
        stateLock.lock()
        isActive = false
        stateLock.unlock()

        renderTimer?.cancel()
        renderTimer = nil
    }

    public func finishWriting() async throws -> URL {
        deactivateRenderLoop()

        return try await withCheckedThrowingContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: VideoCompositorError.failedToStartWriting("Compositor released."))
                    return
                }
                guard let writer = self.assetWriter else {
                    continuation.resume(throwing: VideoCompositorError.failedToStartWriting("No active writer."))
                    return
                }

                if !self.sessionStarted {
                    writer.cancelWriting()
                    self.cleanupWriterReferences()
                    continuation.resume(throwing: VideoCompositorError.failedToStartWriting("No video frames were captured."))
                    return
                }

                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()

                let destURL = self.outputURL
                writer.finishWriting { [weak self] in
                    let status = writer.status
                    let error = writer.error
                    self?.cleanupWriterReferences()

                    if status == .completed {
                        continuation.resume(returning: destURL)
                    } else {
                        continuation.resume(
                            throwing: error ?? VideoCompositorError.failedToStartWriting("Failed to finalize MP4.")
                        )
                    }
                }
            }
        }
    }

    public func cancelWriting() {
        stateLock.lock()
        isActive = false
        stateLock.unlock()

        renderTimer?.cancel()
        renderTimer = nil

        writerQueue.async { [weak self] in
            guard let self else { return }
            self.assetWriter?.cancelWriting()
            try? FileManager.default.removeItem(at: self.outputURL)
            self.cleanupWriterReferences()
        }
    }

    private func cleanupWriterReferences() {
        assetWriter = nil
        videoInput = nil
        pixelBufferAdaptor = nil
        audioInput = nil
        sessionStarted = false
    }

    // MARK: - Frame Rendering & Composition

    private func tickRenderFrame() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())

        stateLock.lock()
        let active = isActive
        let paused = isPaused
        let pausedOffset = totalPausedDuration
        stateLock.unlock()

        guard active, !paused else { return }

        let adjustedPTS = CMTimeSubtract(now, pausedOffset)
        _ = renderAndAppendFrame(atAdjustedPTS: adjustedPTS)
    }

    @discardableResult
    private func renderAndAppendFrame(atAdjustedPTS pts: CMTime) -> Bool {
        stateLock.lock()
        let screenBuffer = latestScreenBuffer
        let cameraBuffer = latestCameraBuffer
        let layout = bubbleLayout
        let mode = targetMode
        let mirror = mirrorCamera

        // Animate smoothly over ~0.25s (about 7.5 frames at 30fps)
        let targetProgress: CGFloat = (mode == .cameraOnly) ? 1.0 : 0.0
        let step = CGFloat(1.0 / max(1.0, Double(fps) * 0.25))
        if transitionProgress < targetProgress {
            transitionProgress = min(targetProgress, transitionProgress + step)
        } else if transitionProgress > targetProgress {
            transitionProgress = max(targetProgress, transitionProgress - step)
        }
        let progress = transitionProgress
        stateLock.unlock()

        // Wait until we have at least one usable frame for the current mode before starting the MP4 session
        if progress < 0.99 && screenBuffer == nil && cameraBuffer == nil {
            return false
        }
        if progress >= 0.99 && cameraBuffer == nil && screenBuffer == nil {
            return false
        }

        let compositeImage = Self.composeFrame(
            screenBuffer: screenBuffer,
            cameraBuffer: cameraBuffer,
            layout: layout,
            transitionProgress: progress,
            mirrorCamera: mirror,
            outputSize: outputSize
        )

        var appended = false
        writerQueue.sync {
            guard let writer = self.assetWriter,
                  let vInput = self.videoInput,
                  let adaptor = self.pixelBufferAdaptor,
                  writer.status == .writing
            else {
                return
            }

            if self.lastVideoPTS.isValid && CMTimeCompare(pts, self.lastVideoPTS) <= 0 {
                return
            }

            guard vInput.isReadyForMoreMediaData else { return }

            guard let pool = adaptor.pixelBufferPool else { return }
            var pixelBufferOut: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
            guard status == kCVReturnSuccess, let dstBuffer = pixelBufferOut else { return }

            self.ciContext.render(
                compositeImage,
                to: dstBuffer,
                bounds: CGRect(origin: .zero, size: self.outputSize),
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )

            if !self.sessionStarted {
                writer.startSession(atSourceTime: pts)
                self.sessionStarted = true
                self.sessionStartPTS = pts
            }

            if adaptor.append(dstBuffer, withPresentationTime: pts) {
                self.lastVideoPTS = pts
                appended = true
            } else if let err = writer.error {
                self.onWriterError?(err)
            }
        }
        return appended
    }

    private func enqueueAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer, pts: CMTime) {
        writerQueue.async { [weak self] in
            guard let self,
                  let writer = self.assetWriter,
                  let aInput = self.audioInput,
                  writer.status == .writing,
                  self.sessionStarted
            else {
                return
            }

            if CMTimeCompare(pts, self.sessionStartPTS) < 0 {
                return
            }
            if self.lastAudioPTS.isValid && CMTimeCompare(pts, self.lastAudioPTS) <= 0 {
                return
            }

            if aInput.isReadyForMoreMediaData {
                if aInput.append(sampleBuffer) {
                    self.lastAudioPTS = pts
                    self.appendedAudioBuffersCount += 1
                } else if let err = writer.error {
                    self.onWriterError?(err)
                }
            }
        }
    }

    // MARK: - CoreImage Frame Composition (Deterministic & Unit-Testable)

    public static func composeFrame(
        screenBuffer: CVPixelBuffer?,
        cameraBuffer: CVPixelBuffer?,
        layout: NormalizedBubbleLayout,
        transitionProgress: CGFloat,
        mirrorCamera: Bool,
        outputSize: CGSize
    ) -> CIImage {
        let canvasRect = CGRect(origin: .zero, size: outputSize)
        let darkBackdrop = CIImage(color: CIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1.0)).cropped(to: canvasRect)

        let clampedProgress = min(max(transitionProgress, 0.0), 1.0)
        let easedT = clampedProgress * clampedProgress * (3.0 - 2.0 * clampedProgress)

        let rawCameraImage: CIImage? = cameraBuffer.map { buffer in
            var img = CIImage(cvPixelBuffer: buffer)
            // Normalize origin to (0, 0)
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.origin.x, y: -img.extent.origin.y))
            if mirrorCamera {
                img = img.transformed(by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                    .translatedBy(x: -img.extent.width, y: 0))
            }
            return img
        }

        // Full Camera-Only Mode: render ONLY the camera frame filling the entire canvas.
        if easedT >= 0.999 {
            guard let camImg = rawCameraImage else {
                return darkBackdrop
            }
            return aspectFill(camImg, into: canvasRect).composited(over: darkBackdrop).cropped(to: canvasRect)
        }

        // Screen + Camera Circle Mode (or transitioning between modes)
        var baseLayer = darkBackdrop
        if let screenBuffer {
            var screenImg = CIImage(cvPixelBuffer: screenBuffer)
            screenImg = screenImg.transformed(by: CGAffineTransform(translationX: -screenImg.extent.origin.x, y: -screenImg.extent.origin.y))
            let fittedScreen = aspectFill(screenImg, into: canvasRect)
            baseLayer = fittedScreen.composited(over: darkBackdrop).cropped(to: canvasRect)
        }

        if easedT > 0.001 {
            let dimAlpha = 0.45 * easedT
            let dimLayer = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: dimAlpha)).cropped(to: canvasRect)
            baseLayer = dimLayer.composited(over: baseLayer)
        }

        guard let camImg = rawCameraImage else {
            return baseLayer
        }

        let bubbleDiameter = max(60.0, layout.diameterRatioToHeight * outputSize.height)
        let halfD = bubbleDiameter / 2.0
        let margin = max(12.0, outputSize.height * 0.018)
        let clampedCX = min(max(layout.centerX * outputSize.width, halfD + margin), outputSize.width - halfD - margin)
        let clampedCY = min(max(layout.centerY * outputSize.height, halfD + margin), outputSize.height - halfD - margin)

        let bubbleRect = CGRect(
            x: clampedCX - halfD,
            y: clampedCY - halfD,
            width: bubbleDiameter,
            height: bubbleDiameter
        )

        let curRect = CGRect(
            x: lerp(bubbleRect.origin.x, canvasRect.origin.x, easedT),
            y: lerp(bubbleRect.origin.y, canvasRect.origin.y, easedT),
            width: lerp(bubbleRect.size.width, canvasRect.size.width, easedT),
            height: lerp(bubbleRect.size.height, canvasRect.size.height, easedT)
        )
        let curRadius = lerp(halfD, 0.0, easedT)

        let ringVisibility = max(0.0, 1.0 - easedT)
        if ringVisibility > 0.01 {
            // Soft shadow behind circular bubble
            let shadowShape = roundedRectImage(
                rect: curRect.offsetBy(dx: 0, dy: -3),
                radius: curRadius,
                color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.42 * ringVisibility),
                canvasRect: canvasRect
            )
            let blurredShadow = shadowShape.applyingGaussianBlur(sigma: 10).cropped(to: canvasRect)
            baseLayer = blurredShadow.composited(over: baseLayer)

            // Crisp white border ring
            let borderThickness = max(2.5, outputSize.height * 0.004)
            let borderRect = curRect.insetBy(dx: -borderThickness, dy: -borderThickness)
            let borderShape = roundedRectImage(
                rect: borderRect,
                radius: curRadius + borderThickness,
                color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.94 * ringVisibility),
                canvasRect: canvasRect
            )
            baseLayer = borderShape.composited(over: baseLayer)
        }

        let filledCam = aspectFill(camImg, into: curRect)
        let mask = roundedRectImage(
            rect: curRect,
            radius: curRadius,
            color: CIColor(red: 1, green: 1, blue: 1, alpha: 1),
            canvasRect: canvasRect
        )

        let blendFilter = CIFilter.blendWithAlphaMask()
        blendFilter.inputImage = filledCam
        blendFilter.backgroundImage = baseLayer
        blendFilter.maskImage = mask

        return (blendFilter.outputImage ?? baseLayer).cropped(to: canvasRect)
    }

    private static func aspectFill(_ image: CIImage, into targetRect: CGRect) -> CIImage {
        let srcSize = image.extent.size
        guard srcSize.width > 0, srcSize.height > 0, targetRect.width > 0, targetRect.height > 0 else {
            return image
        }
        let scale = max(targetRect.width / srcSize.width, targetRect.height / srcSize.height)
        let scaledW = srcSize.width * scale
        let scaledH = srcSize.height * scale
        let tx = targetRect.midX - scaledW / 2.0 - image.extent.origin.x * scale
        let ty = targetRect.midY - scaledH / 2.0 - image.extent.origin.y * scale

        let transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: scale, y: scale)
        return image.transformed(by: transform).cropped(to: targetRect)
    }

    private static func roundedRectImage(
        rect: CGRect,
        radius: CGFloat,
        color: CIColor,
        canvasRect: CGRect
    ) -> CIImage {
        let generator = CIFilter.roundedRectangleGenerator()
        generator.extent = rect
        generator.radius = Float(max(0, radius))
        generator.color = color
        let generated = generator.outputImage ?? CIImage.empty()
        return generated.composited(over: CIImage.clear).cropped(to: canvasRect)
    }

    @inline(__always)
    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}
