import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

public final class CameraCaptureService: NSObject, @unchecked Sendable {
    public let videoSession = AVCaptureSession()
    public let audioSession = AVCaptureSession()

    /// Exposed for CameraPreviewLayerView compatibility.
    public var session: AVCaptureSession { videoSession }

    private let videoSessionQueue = DispatchQueue(label: "com.freeloom.camera.videoSession", qos: .userInteractive)
    private let audioSessionQueue = DispatchQueue(label: "com.freeloom.camera.audioSession", qos: .userInteractive)
    private let videoOutputQueue = DispatchQueue(label: "com.freeloom.camera.video", qos: .userInteractive)
    private let audioOutputQueue = DispatchQueue(label: "com.freeloom.camera.audio", qos: .userInteractive)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    private var currentVideoInput: AVCaptureDeviceInput?
    private var currentAudioInput: AVCaptureDeviceInput?
    private var isVideoConfigured = false
    private var isAudioConfigured = false

    private let callbackLock = NSLock()
    private var _onVideoFrame: (@Sendable (CVPixelBuffer) -> Void)?
    private var _onAudioBuffer: (@Sendable (CMSampleBuffer) -> Void)?

    public var onVideoFrame: (@Sendable (CVPixelBuffer) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onVideoFrame }
        set { callbackLock.lock(); _onVideoFrame = newValue; callbackLock.unlock() }
    }

    public var onAudioBuffer: (@Sendable (CMSampleBuffer) -> Void)? {
        get { callbackLock.lock(); defer { callbackLock.unlock() }; return _onAudioBuffer }
        set { callbackLock.lock(); _onAudioBuffer = newValue; callbackLock.unlock() }
    }

    public override init() {
        super.init()
    }

    public func start(cameraID: String?, microphoneID: String?) {
        startVideo(cameraID: cameraID)
        startAudio(microphoneID: microphoneID)
    }

    public func startVideo(cameraID: String?) {
        videoSessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureVideoSession(cameraID: cameraID)
            if self.currentVideoInput != nil && !self.videoSession.isRunning {
                self.videoSession.startRunning()
            }
        }
    }

    public func startAudio(microphoneID: String?) {
        audioSessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureAudioSession(microphoneID: microphoneID)
            if self.currentAudioInput != nil && !self.audioSession.isRunning {
                self.audioSession.startRunning()
            }
        }
    }

    public func stop() {
        videoSessionQueue.async { [weak self] in
            guard let self else { return }
            if self.videoSession.isRunning {
                self.videoSession.stopRunning()
            }
        }
        audioSessionQueue.async { [weak self] in
            guard let self else { return }
            if self.audioSession.isRunning {
                self.audioSession.stopRunning()
            }
        }
    }

    public func updateDevices(cameraID: String?, microphoneID: String?) {
        startVideo(cameraID: cameraID)
        startAudio(microphoneID: microphoneID)
    }

    private func configureVideoSession(cameraID: String?) {
        videoSession.beginConfiguration()
        if !isVideoConfigured {
            videoSession.sessionPreset = .hd1280x720
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoOutputQueue)
            if videoSession.canAddOutput(videoOutput) {
                videoSession.addOutput(videoOutput)
            }
            isVideoConfigured = true
        }
        applyCamera(cameraID: cameraID)
        videoSession.commitConfiguration()
    }

    private func configureAudioSession(microphoneID: String?) {
        audioSession.beginConfiguration()
        if !isAudioConfigured {
            // Deliver native device PCM and let AudioMixer normalize channels & sample rate cleanly.
            audioOutput.audioSettings = nil
            audioOutput.setSampleBufferDelegate(self, queue: audioOutputQueue)
            if audioSession.canAddOutput(audioOutput) {
                audioSession.addOutput(audioOutput)
            }
            isAudioConfigured = true
        }
        applyMicrophone(microphoneID: microphoneID)
        audioSession.commitConfiguration()

        if currentAudioInput == nil && audioSession.isRunning {
            audioSession.stopRunning()
        }
    }

    private func applyCamera(cameraID: String?) {
        if let existing = currentVideoInput {
            videoSession.removeInput(existing)
            currentVideoInput = nil
        }

        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }

        let device: AVCaptureDevice?
        if let cameraID, let matched = AVCaptureDevice(uniqueID: cameraID) {
            device = matched
        } else {
            device = AVCaptureDevice.default(for: .video)
        }

        guard let device, let input = try? AVCaptureDeviceInput(device: device), videoSession.canAddInput(input) else {
            return
        }
        videoSession.addInput(input)
        currentVideoInput = input
    }

    private func applyMicrophone(microphoneID: String?) {
        if let existing = currentAudioInput {
            audioSession.removeInput(existing)
            currentAudioInput = nil
        }

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        guard let microphoneID else { return }

        let device = AVCaptureDevice(uniqueID: microphoneID) ?? AVCaptureDevice.default(for: .audio)
        guard let device, let input = try? AVCaptureDeviceInput(device: device), audioSession.canAddInput(input) else {
            return
        }
        audioSession.addInput(input)
        currentAudioInput = input
    }
}

extension CameraCaptureService: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            onVideoFrame?(pixelBuffer)
        } else if output === audioOutput {
            onAudioBuffer?(sampleBuffer)
        }
    }
}
