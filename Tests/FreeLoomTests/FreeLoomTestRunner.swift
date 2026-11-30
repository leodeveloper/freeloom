import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import FreeLoomCore
import ScreenCaptureKit

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: Bool, _ message: String) throws {
    if !condition {
        throw TestFailure(description: message)
    }
}

@main
struct FreeLoomTestRunner {
    static func main() async {
        let tests: [(String, () async throws -> Void)] = [
            ("testOutputPathGeneratorAvoidsCollisionsAndTargetsDesktopMP4", testOutputPathGeneratorAvoidsCollisionsAndTargetsDesktopMP4),
            ("testRecommendedOutputSizeIsEvenAndProportional", testRecommendedOutputSizeIsEvenAndProportional),
            ("testPermissionDeniedErrorDetection", testPermissionDeniedErrorDetection),
            ("testAudioMixerCombinesMicAndSystemAudio", testAudioMixerCombinesMicAndSystemAudio),
            ("testAudioClockMismatchAndMono44100Resampling", testAudioClockMismatchAndMono44100Resampling),
            ("testSystemAudioFallbackWhenMicStalls", testSystemAudioFallbackWhenMicStalls),
            ("testCompositorPixelsInScreenAndCameraVsCameraOnly", testCompositorPixelsInScreenAndCameraVsCameraOnly),
            ("testEndToEndMP4WritingWithLiveModeSwitchingPauseAndAudio", testEndToEndMP4WritingWithLiveModeSwitchingPauseAndAudio)
        ]

        var passed = 0
        for (name, body) in tests {
            do {
                try await body()
                print("PASS: \(name)")
                passed += 1
            } catch {
                fputs("FAIL: \(name) -> \(error)\n", stderr)
                exit(1)
            }
        }
        print("\nAll \(passed)/\(tests.count) tests passed!")
    }

    static func testOutputPathGeneratorAvoidsCollisionsAndTargetsDesktopMP4() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeloom-path-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let firstURL = OutputPathGenerator.makeDesktopMP4URL(in: tempDir, date: fixedDate)
        try check(firstURL.pathExtension == "mp4", "Expected .mp4 extension")
        try check(firstURL.lastPathComponent.hasPrefix("FreeLoom Recording "), "Unexpected filename prefix")

        FileManager.default.createFile(atPath: firstURL.path, contents: Data())
        let secondURL = OutputPathGenerator.makeDesktopMP4URL(in: tempDir, date: fixedDate)
        try check(firstURL != secondURL, "Expected unique filename on collision")
        try check(secondURL.lastPathComponent.hasSuffix(" (2).mp4"), "Expected (2).mp4 suffix")

        let defaultDesktop = OutputPathGenerator.desktopDirectory()
        try check(defaultDesktop.lastPathComponent == "Desktop", "Expected Desktop directory")
    }

    static func testRecommendedOutputSizeIsEvenAndProportional() throws {
        let retina16x10 = VideoCompositor.recommendedOutputSize(forDisplaySize: CGSize(width: 2560, height: 1600))
        try check(retina16x10 == CGSize(width: 1920, height: 1200), "Expected 1920x1200, got \(retina16x10)")

        let uhd16x9 = VideoCompositor.recommendedOutputSize(forDisplaySize: CGSize(width: 3840, height: 2160))
        try check(uhd16x9 == CGSize(width: 1920, height: 1080), "Expected 1920x1080, got \(uhd16x9)")

        let oddInput = VideoCompositor.normalizedEvenSize(CGSize(width: 1281, height: 721))
        try check(Int(oddInput.width) % 2 == 0 && Int(oddInput.height) % 2 == 0, "Expected even dimensions")
    }

    static func testPermissionDeniedErrorDetection() throws {
        let declined = NSError(
            domain: SCStreamErrorDomain,
            code: SCStreamError.userDeclined.rawValue,
            userInfo: nil
        )
        try check(PermissionsManager.isScreenCaptureDeniedError(declined), "Expected -3801 to be detected as userDeclined")

        let other = NSError(domain: SCStreamErrorDomain, code: SCStreamError.failedToStart.rawValue, userInfo: nil)
        try check(!PermissionsManager.isScreenCaptureDeniedError(other), "Other SCStreamError should not be userDeclined")
    }

    static func testAudioMixerCombinesMicAndSystemAudio() throws {
        let mixer = AudioMixer()
        let pts = CMTime(seconds: 0.0, preferredTimescale: 48_000)
        let sysBuf = try makeToneSampleBuffer(pts: pts, frameCount: 1024, freqHz: 440, amplitude: 0.25)
        let micBuf = try makeToneSampleBuffer(pts: pts, frameCount: 1024, freqHz: 880, amplitude: 0.25)

        mixer.enqueueSystemAudio(sysBuf)
        let (mixed, rms) = mixer.processMicrophoneBuffer(micBuf, timestamp: pts, mixSystemAudio: true)
        try check(mixed != nil, "Expected non-nil mixed sample buffer")
        try check(rms > 0.1, "Expected positive mic RMS level")

        let extracted = AudioMixer.extractInterleavedStereoFloat32(from: mixed!)
        try check(extracted.count == 2048, "Expected 2048 interleaved stereo floats")
        // Combined signal peak should exceed individual 0.25 amplitude
        let peak = extracted.map { abs($0) }.max() ?? 0
        try check(peak > 0.35, "Expected mixed peak > 0.35, got \(peak)")
    }

    static func testAudioClockMismatchAndMono44100Resampling() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeloom-audio-clock-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appendingPathComponent("clock-mismatch.mp4")
        let outputSize = CGSize(width: 640, height: 360)
        let screenBlue = try makeSolidPixelBuffer(width: 640, height: 360, r: 20, g: 85, b: 235)
        let cameraRed = try makeSolidPixelBuffer(width: 640, height: 360, r: 235, g: 35, b: 40)

        let compositor = VideoCompositor(
            outputURL: outputURL,
            outputSize: outputSize,
            fps: 30,
            initialMode: .screenAndCamera,
            mirrorCamera: false
        )
        compositor.updateScreenFrame(screenBlue)
        compositor.updateCameraFrame(cameraRed)

        try compositor.startWriting(enableMicrophone: true, enableSystemAudio: true, startRenderLoop: false)

        // Video session starts on host clock epoch (~33250s)
        let hostBaseSeconds = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        for i in 0..<15 {
            let vPTS = CMTime(seconds: hostBaseSeconds + Double(i) / 30.0, preferredTimescale: 600)
            try check(compositor.appendManualFrame(at: vPTS), "Failed appending video frame \(i)")
            try await Task.sleep(for: .milliseconds(15))
        }

        // Meanwhile microphone delivers Mono 44.1 kHz Int16 buffers anchored at 0.25s (totally different epoch!)
        for j in 0..<18 {
            let micPTS = CMTime(seconds: 0.25 + Double(j) * 0.04, preferredTimescale: 44_100)
            let micBuf = try makeMono44100Int16SampleBuffer(pts: micPTS, frameCount: 1764, freqHz: 440)
            compositor.handleMicrophoneSampleBuffer(micBuf)
        }

        // Wait briefly for writerQueue audio blocks, then finalize
        try await Task.sleep(for: .milliseconds(150))
        let finalURL = try await compositor.finishWriting()
        try check(compositor.appendedAudioBuffersCount > 0, "Expected audio buffers to be appended despite clock mismatch")

        let decodedRMS = try await decodeAudioRMS(fromMP4: finalURL)
        try check(decodedRMS > 0.05, "Expected audible decoded AAC audio (RMS > 0.05), got \(decodedRMS)")
    }

    static func testSystemAudioFallbackWhenMicStalls() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeloom-sysaudio-fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appendingPathComponent("sys-fallback.mp4")
        let outputSize = CGSize(width: 640, height: 360)
        let screenBlue = try makeSolidPixelBuffer(width: 640, height: 360, r: 20, g: 85, b: 235)

        let compositor = VideoCompositor(
            outputURL: outputURL,
            outputSize: outputSize,
            fps: 30,
            initialMode: .screenAndCamera,
            mirrorCamera: false
        )
        compositor.updateScreenFrame(screenBlue)
        try compositor.startWriting(enableMicrophone: true, enableSystemAudio: true, startRenderLoop: false)

        let hostBaseSeconds = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
        for i in 0..<15 {
            let vPTS = CMTime(seconds: hostBaseSeconds + Double(i) / 30.0, preferredTimescale: 600)
            try check(compositor.appendManualFrame(at: vPTS), "Failed appending video frame \(i)")
            try await Task.sleep(for: .milliseconds(15))
        }

        // Wait past the 0.45s mic-grace threshold with zero mic buffers, then deliver system audio
        try await Task.sleep(for: .milliseconds(400))
        for j in 0..<12 {
            let sysPTS = CMTime(seconds: hostBaseSeconds + 0.55 + Double(j) * 0.02, preferredTimescale: 48_000)
            let sysBuf = try makeToneSampleBuffer(pts: sysPTS, frameCount: 960, freqHz: 523.25, amplitude: 0.35)
            compositor.handleSystemAudioSampleBuffer(sysBuf)
        }

        try await Task.sleep(for: .milliseconds(150))
        let finalURL = try await compositor.finishWriting()
        try check(compositor.appendedAudioBuffersCount > 0, "Expected system audio fallback to append buffers")

        let decodedRMS = try await decodeAudioRMS(fromMP4: finalURL)
        try check(decodedRMS > 0.05, "Expected audible fallback AAC audio (RMS > 0.05), got \(decodedRMS)")
    }

    static func testCompositorPixelsInScreenAndCameraVsCameraOnly() throws {
        let outputSize = CGSize(width: 640, height: 360)
        let screenBlue = try makeSolidPixelBuffer(width: 640, height: 360, r: 20, g: 80, b: 240)
        let cameraRed = try makeSolidPixelBuffer(width: 320, height: 240, r: 235, g: 40, b: 40)
        let layout = NormalizedBubbleLayout(centerX: 0.15, centerY: 0.22, diameterRatioToHeight: 0.28)

        let ciContext = CIContext()

        // Mode 1: Screen + Circle Face (transitionProgress = 0.0)
        let pipImage = VideoCompositor.composeFrame(
            screenBuffer: screenBlue,
            cameraBuffer: cameraRed,
            layout: layout,
            transitionProgress: 0.0,
            mirrorCamera: false,
            outputSize: outputSize
        )
        let pipCenter = samplePixel(ciContext: ciContext, image: pipImage, size: outputSize, normX: 0.5, normY: 0.5)
        try check(pipCenter.b > 180 && pipCenter.r < 80, "Center in PiP mode should show screen blue, got \(pipCenter)")

        let pipBubble = samplePixel(ciContext: ciContext, image: pipImage, size: outputSize, normX: 0.15, normY: 0.22)
        try check(pipBubble.r > 180 && pipBubble.b < 80, "Bubble in PiP mode should show camera red, got \(pipBubble)")

        // Mode 2: Face Only (transitionProgress = 1.0)
        let camOnlyImage = VideoCompositor.composeFrame(
            screenBuffer: screenBlue,
            cameraBuffer: cameraRed,
            layout: layout,
            transitionProgress: 1.0,
            mirrorCamera: false,
            outputSize: outputSize
        )
        let camCenter = samplePixel(ciContext: ciContext, image: camOnlyImage, size: outputSize, normX: 0.5, normY: 0.5)
        let camCorner = samplePixel(ciContext: ciContext, image: camOnlyImage, size: outputSize, normX: 0.9, normY: 0.9)
        try check(camCenter.r > 180 && camCenter.b < 80, "Center in Face Only mode must show camera red, got \(camCenter)")
        try check(camCorner.r > 180 && camCorner.b < 80, "Corner in Face Only mode must show camera red, got \(camCorner)")
    }

    static func testEndToEndMP4WritingWithLiveModeSwitchingPauseAndAudio() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("freeloom-mp4-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appendingPathComponent("test-recording.mp4")
        let outputSize = CGSize(width: 640, height: 360)
        let layout = NormalizedBubbleLayout(centerX: 0.18, centerY: 0.25, diameterRatioToHeight: 0.30)

        let screenBlue = try makeSolidPixelBuffer(width: 640, height: 360, r: 20, g: 85, b: 235)
        let cameraRed = try makeSolidPixelBuffer(width: 640, height: 360, r: 235, g: 35, b: 40)

        let compositor = VideoCompositor(
            outputURL: outputURL,
            outputSize: outputSize,
            fps: 30,
            initialMode: .screenAndCamera,
            initialLayout: layout,
            mirrorCamera: false
        )
        compositor.updateScreenFrame(screenBlue)
        compositor.updateCameraFrame(cameraRed)

        try compositor.startWriting(
            enableMicrophone: true,
            enableSystemAudio: true,
            startRenderLoop: false
        )

        let fps = 30
        // Segment 1 (0.0s .. 0.4s): Screen + Circle Face
        for i in 0..<12 {
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            try check(compositor.appendManualFrame(at: pts), "Failed appending frame \(i)")
            if i % 3 == 0 {
                let audioBuf = try makeToneSampleBuffer(pts: pts, frameCount: 4800, freqHz: 440, amplitude: 0.25)
                compositor.appendManualAudioBuffer(audioBuf)
            }
        }

        // Segment 2 (0.4s .. 0.8s): Click circle -> Switch to Face Only mid-recording
        compositor.setMode(.cameraOnly, instant: true)
        for i in 12..<24 {
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            try check(compositor.appendManualFrame(at: pts), "Failed appending frame \(i)")
            if i % 3 == 0 {
                let audioBuf = try makeToneSampleBuffer(pts: pts, frameCount: 4800, freqHz: 660, amplitude: 0.25)
                compositor.appendManualAudioBuffer(audioBuf)
            }
        }

        // Simulate Pause & Resume for 2 seconds in wall-clock time
        compositor.setPaused(true, at: CMTime(seconds: 10.0, preferredTimescale: 600))
        compositor.setPaused(false, at: CMTime(seconds: 12.0, preferredTimescale: 600))

        // Segment 3 (0.8s .. 1.2s): Move back to Screen + Circle Face while recording
        compositor.setMode(.screenAndCamera, instant: true)
        for i in 24..<36 {
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            try check(compositor.appendManualFrame(at: pts), "Failed appending frame \(i)")
            if i % 3 == 0 {
                let audioBuf = try makeToneSampleBuffer(pts: pts, frameCount: 4800, freqHz: 440, amplitude: 0.25)
                compositor.appendManualAudioBuffer(audioBuf)
            }
        }

        let finalURL = try await compositor.finishWriting()
        try check(FileManager.default.fileExists(atPath: finalURL.path), "Output MP4 file missing")

        let asset = AVURLAsset(url: finalURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        try check(videoTracks.count == 1, "MP4 must contain 1 H.264 video track")
        try check(audioTracks.count == 1, "MP4 must contain 1 AAC audio track")

        let duration = CMTimeGetSeconds(try await asset.load(.duration))
        try check(duration > 1.0 && duration < 1.6, "Expected ~1.2s MP4 duration, got \(duration)")

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        // Segment 1 frame (Screen + Circle Face)
        let img1 = try await copyCGImage(generator: generator, at: CMTime(seconds: 0.2, preferredTimescale: 600))
        let seg1Center = sampleCGImagePixel(img1, normX: 0.5, normY: 0.5)
        let seg1Bubble = sampleCGImagePixel(img1, normX: 0.18, normY: 0.25)
        try check(seg1Center.b > 170 && seg1Center.r < 90, "Seg 1 center must be screen blue, got \(seg1Center)")
        try check(seg1Bubble.r > 170 && seg1Bubble.b < 90, "Seg 1 bubble must be face red, got \(seg1Bubble)")

        // Segment 2 frame (Face Only)
        let img2 = try await copyCGImage(generator: generator, at: CMTime(seconds: 0.6, preferredTimescale: 600))
        let seg2Center = sampleCGImagePixel(img2, normX: 0.5, normY: 0.5)
        let seg2Corner = sampleCGImagePixel(img2, normX: 0.9, normY: 0.9)
        try check(seg2Center.r > 170 && seg2Center.b < 90, "Seg 2 center must be face red only, got \(seg2Center)")
        try check(seg2Corner.r > 170 && seg2Corner.b < 90, "Seg 2 corner must be face red only, got \(seg2Corner)")

        // Segment 3 frame (Back to Screen + Circle Face)
        let img3 = try await copyCGImage(generator: generator, at: CMTime(seconds: 1.0, preferredTimescale: 600))
        let seg3Center = sampleCGImagePixel(img3, normX: 0.5, normY: 0.5)
        let seg3Bubble = sampleCGImagePixel(img3, normX: 0.18, normY: 0.25)
        try check(seg3Center.b > 170 && seg3Center.r < 90, "Seg 3 center must return to screen blue, got \(seg3Center)")
        try check(seg3Bubble.r > 170 && seg3Bubble.b < 90, "Seg 3 bubble must return to face red, got \(seg3Bubble)")
    }

    // MARK: - Helpers

    private static func makeSolidPixelBuffer(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw TestFailure(description: "CVPixelBufferCreate failed")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = ptr + y * bytesPerRow
                for x in 0..<width {
                    row[x * 4 + 0] = b
                    row[x * 4 + 1] = g
                    row[x * 4 + 2] = r
                    row[x * 4 + 3] = 255
                }
            }
        }
        return buffer
    }

    private static func samplePixel(
        ciContext: CIContext,
        image: CIImage,
        size: CGSize,
        normX: CGFloat,
        normY: CGFloat
    ) -> (r: UInt8, g: UInt8, b: UInt8) {
        let px = min(max(Int(normX * size.width), 0), Int(size.width) - 1)
        let py = min(max(Int(normY * size.height), 0), Int(size.height) - 1)
        var bitmap = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            image,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: px, y: py, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return (bitmap[0], bitmap[1], bitmap[2])
    }

    private static func sampleCGImagePixel(
        _ cgImage: CGImage,
        normX: CGFloat,
        normY: CGFloat
    ) -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        let px = min(max(Int(normX * CGFloat(w)), 0), w - 1)
        let pyFromTop = min(max(Int((1.0 - normY) * CGFloat(h)), 0), h - 1)

        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        ctx?.draw(cgImage, in: CGRect(x: -px, y: -(h - 1 - pyFromTop), width: w, height: h))
        return (pixel[0], pixel[1], pixel[2])
    }

    private static func copyCGImage(generator: AVAssetImageGenerator, at time: CMTime) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { image, _, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? TestFailure(description: "Image generation failed"))
                }
            }
        }
    }

    private static func makeToneSampleBuffer(
        pts: CMTime,
        frameCount: Int,
        freqHz: Double,
        amplitude: Float
    ) throws -> CMSampleBuffer {
        var samples = [Float](repeating: 0, count: frameCount * 2)
        for i in 0..<frameCount {
            let val = sinf(Float(2.0 * Double.pi * freqHz * Double(i) / AudioMixer.sampleRate)) * amplitude
            samples[i * 2] = val
            samples[i * 2 + 1] = val
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: AudioMixer.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard let formatDesc = desc else { throw TestFailure(description: "CMAudioFormatDescriptionCreate failed") }

        let byteCount = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &block
        )
        guard let blockBuffer = block else { throw TestFailure(description: "CMBlockBufferCreate failed") }

        _ = samples.withUnsafeBytes { ptr in
            CMBlockBufferReplaceDataBytes(
                with: ptr.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }

        var sbuf: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sbuf
        )
        guard let result = sbuf else { throw TestFailure(description: "CMSampleBufferCreate failed") }
        return result
    }

    private static func makeMono44100Int16SampleBuffer(
        pts: CMTime,
        frameCount: Int,
        freqHz: Double
    ) throws -> CMSampleBuffer {
        var samples = [Int16](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let val = sin(2.0 * Double.pi * freqHz * Double(i) / 44_100.0) * 0.4
            samples[i] = Int16(val * Double(Int16.max))
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard let formatDesc = desc else { throw TestFailure(description: "CMAudioFormatDescriptionCreate mono failed") }

        let byteCount = samples.count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &block
        )
        guard let blockBuffer = block else { throw TestFailure(description: "CMBlockBufferCreate mono failed") }

        _ = samples.withUnsafeBytes { ptr in
            CMBlockBufferReplaceDataBytes(
                with: ptr.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }

        var sbuf: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sbuf
        )
        guard let result = sbuf else { throw TestFailure(description: "CMSampleBufferCreate mono failed") }
        return result
    }

    private static func decodeAudioRMS(fromMP4 url: URL) async throws -> Float {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else {
            throw TestFailure(description: "No audio track in MP4")
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        reader.add(output)
        guard reader.startReading() else {
            throw TestFailure(description: "AVAssetReader failed to start")
        }

        var allSamples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            let chunk = AudioMixer.extractInterleavedStereoFloat32(from: buffer)
            allSamples.append(contentsOf: chunk)
        }
        return AudioMixer.computeRMS(allSamples)
    }
}
