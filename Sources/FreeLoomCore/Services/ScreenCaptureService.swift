import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

public final class ScreenCaptureService: NSObject, @unchecked Sendable {
    private var stream: SCStream?
    private let videoQueue = DispatchQueue(label: "com.freeloom.screen.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.freeloom.screen.audio", qos: .userInteractive)

    private let callbackLock = NSLock()
    private var _onScreenFrame: (@Sendable (CVPixelBuffer) -> Void)?
    private var _onSystemAudio: (@Sendable (CMSampleBuffer) -> Void)?
    private var _onStreamError: (@Sendable (Error) -> Void)?

    public var onScreenFrame: (@Sendable (CVPixelBuffer) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onScreenFrame }
        set { callbackLock.lock(); _onScreenFrame = newValue; callbackLock.unlock() }
    }

    public var onSystemAudio: (@Sendable (CMSampleBuffer) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onSystemAudio }
        set { callbackLock.lock(); _onSystemAudio = newValue; callbackLock.unlock() }
    }

    public var onStreamError: (@Sendable (Error) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onStreamError }
        set { callbackLock.lock(); _onStreamError = newValue; callbackLock.unlock() }
    }

    public override init() {
        super.init()
    }

    public func startCapture(
        displayID: CGDirectDisplayID,
        outputSize: CGSize,
        fps: Int = 30,
        captureSystemAudio: Bool
    ) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(
                domain: "FreeLoom.ScreenCapture",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No capture display found."]
            )
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == currentPID }

        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        config.width = max(2, Int(outputSize.width))
        config.height = max(2, Int(outputSize.height))
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.queueDepth = 5
        config.capturesAudio = captureSystemAudio
        if captureSystemAudio {
            config.sampleRate = Int(AudioMixer.sampleRate)
            config.channelCount = Int(AudioMixer.channels)
            config.excludesCurrentProcessAudio = true
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if captureSystemAudio {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await newStream.startCapture()
        self.stream = newStream
    }

    public func stopCapture() async {
        guard let activeStream = stream else { return }
        stream = nil
        do {
            try await activeStream.stopCapture()
        } catch {
            // Stream may already have stopped.
        }
    }
}

extension ScreenCaptureService: SCStreamDelegate, SCStreamOutput {
    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStreamError?(error)
    }

    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }

        switch outputType {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
            else {
                return
            }
            onScreenFrame?(pixelBuffer)

        case .audio:
            onSystemAudio?(sampleBuffer)

        case .microphone:
            break

        @unknown default:
            break
        }
    }
}
