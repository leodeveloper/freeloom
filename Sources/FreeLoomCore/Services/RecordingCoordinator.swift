import AppKit
import AVFoundation
import Combine
import CoreMedia
import Foundation

private final class ActiveCompositorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: VideoCompositor?

    func get() -> VideoCompositor? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ compositor: VideoCompositor?) {
        lock.lock()
        value = compositor
        lock.unlock()
    }
}

@MainActor
public final class RecordingCoordinator: ObservableObject {
    @Published public var recordingState: RecordingState = .idle
    @Published public var captureMode: CaptureMode = .screenAndCamera
    @Published public var bubbleSize: BubbleSize = .medium {
        didSet { onBubbleLayoutInputsChanged?() }
    }
    @Published public var cameraOnlyPreviewSize: CameraOnlyPreviewSize = .compact
    @Published public var mirrorCamera: Bool = true {
        didSet {
            compositor?.setMirrorCamera(mirrorCamera)
        }
    }
    @Published public var useCountdown: Bool = true
    @Published public var captureSystemAudio: Bool = true
    @Published public var enableMicrophone: Bool = true {
        didSet { updateCaptureDevices() }
    }

    @Published public var displays: [DisplayOption] = []
    @Published public var cameras: [DeviceOption] = []
    @Published public var microphones: [DeviceOption] = []

    @Published public var selectedDisplayID: CGDirectDisplayID?
    @Published public var selectedCameraID: String? {
        didSet { updateCaptureDevices() }
    }
    @Published public var selectedMicrophoneID: String? {
        didSet { updateCaptureDevices() }
    }

    @Published public var permissions: PermissionStatus = PermissionsManager.currentStatus()
    @Published public var elapsedSeconds: TimeInterval = 0
    @Published public var micLevel: Float = 0
    @Published public var lastSavedRecording: SavedRecordingInfo?
    @Published public var errorMessage: String?

    public let cameraService = CameraCaptureService()
    private let screenService = ScreenCaptureService()
    private let discoveryService = DeviceDiscoveryService()
    private var compositor: VideoCompositor? {
        didSet { compositorBox.set(compositor) }
    }
    private let compositorBox = ActiveCompositorBox()

    private var currentBubbleLayout = NormalizedBubbleLayout()
    private var countdownTask: Task<Void, Never>?
    private var elapsedTimer: Timer?
    private var activeRecordingStartDate: Date?
    private var accumulatedActiveDuration: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    public var onBubbleLayoutInputsChanged: (() -> Void)?

    public init() {
        setupCallbacks()
        registerNotifications()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func bootstrap() async {
        _ = await PermissionsManager.requestCameraAccess()
        _ = await PermissionsManager.requestMicrophoneAccess()
        await refreshPermissionsLive()
        await refreshDevices()
        cameraService.start(cameraID: selectedCameraID, microphoneID: enableMicrophone ? selectedMicrophoneID : nil)
    }

    public func refreshPermissions() {
        permissions = PermissionsManager.currentStatus()
    }

    public func refreshPermissionsLive() async {
        let base = PermissionsManager.currentStatus()
        let liveScreen = await PermissionsManager.checkScreenRecordingLive()
        permissions = PermissionStatus(
            screenRecording: liveScreen,
            camera: base.camera,
            microphone: base.microphone
        )
    }

    public func requestAllPermissions() async {
        let camDenied = AVCaptureDevice.authorizationStatus(for: .video) == .denied
        let micDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied

        let camOK = await PermissionsManager.requestCameraAccess()
        let micOK = await PermissionsManager.requestMicrophoneAccess()
        _ = PermissionsManager.requestScreenRecordingAccess()
        await refreshPermissionsLive()
        await refreshDevices()
        cameraService.start(cameraID: selectedCameraID, microphoneID: enableMicrophone ? selectedMicrophoneID : nil)

        if !micOK && micDenied {
            PermissionsManager.openMicrophoneSettings()
        } else if !camOK && camDenied {
            PermissionsManager.openCameraSettings()
        }
    }

    public func refreshDevices() async {
        let foundDisplays = await discoveryService.availableDisplays()
        let foundCameras = discoveryService.availableCameras()
        let foundMics = discoveryService.availableMicrophones()

        displays = foundDisplays
        cameras = foundCameras
        microphones = foundMics

        if selectedDisplayID == nil || !foundDisplays.contains(where: { $0.id == selectedDisplayID }) {
            selectedDisplayID = foundDisplays.first?.id
        }
        if selectedCameraID == nil || !foundCameras.contains(where: { $0.id == selectedCameraID }) {
            let defaultCamID = AVCaptureDevice.default(for: .video)?.uniqueID
            if let defaultCamID, foundCameras.contains(where: { $0.id == defaultCamID }) {
                selectedCameraID = defaultCamID
            } else {
                selectedCameraID = foundCameras.first?.id
            }
        }
        if selectedMicrophoneID == nil || !foundMics.contains(where: { $0.id == selectedMicrophoneID }) {
            let defaultMicID = AVCaptureDevice.default(for: .audio)?.uniqueID
            if let defaultMicID, foundMics.contains(where: { $0.id == defaultMicID }) {
                selectedMicrophoneID = defaultMicID
            } else {
                selectedMicrophoneID = foundMics.first?.id
            }
        }
    }

    public var selectedDisplay: DisplayOption? {
        displays.first(where: { $0.id == selectedDisplayID }) ?? displays.first
    }

    // MARK: - Mode & Layout Switching

    public func toggleCaptureMode() {
        let next: CaptureMode = (captureMode == .screenAndCamera) ? .cameraOnly : .screenAndCamera
        setCaptureMode(next)
    }

    public func setCaptureMode(_ mode: CaptureMode) {
        guard captureMode != mode else { return }
        captureMode = mode
        compositor?.setMode(mode, instant: false)
    }

    public func cycleBubbleSize() {
        let all = BubbleSize.allCases
        guard let idx = all.firstIndex(of: bubbleSize) else { return }
        bubbleSize = all[(idx + 1) % all.count]
    }

    public func toggleCameraOnlyPreviewSize() {
        cameraOnlyPreviewSize = (cameraOnlyPreviewSize == .compact) ? .expanded : .compact
    }

    public func updateBubbleLayout(bubbleCircleFrameInScreen: CGRect) {
        guard let displayFrame = selectedDisplay?.frame,
              displayFrame.width > 0,
              displayFrame.height > 0
        else {
            return
        }

        let cx = (bubbleCircleFrameInScreen.midX - displayFrame.minX) / displayFrame.width
        let cy = (bubbleCircleFrameInScreen.midY - displayFrame.minY) / displayFrame.height
        let ratio = bubbleCircleFrameInScreen.height / displayFrame.height

        let layout = NormalizedBubbleLayout(
            centerX: cx,
            centerY: cy,
            diameterRatioToHeight: ratio
        )
        currentBubbleLayout = layout
        compositor?.setBubbleLayout(layout)
    }

    // MARK: - Recording Controls

    public func startRecordingFlow() {
        guard recordingState == .idle else { return }
        errorMessage = nil
        lastSavedRecording = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshPermissionsLive()

            guard self.permissions.screenRecording else {
                _ = PermissionsManager.requestScreenRecordingAccess()
                let liveAfterRequest = await PermissionsManager.checkScreenRecordingLive()
                if !liveAfterRequest {
                    self.errorMessage = "Screen Recording permission isn't active yet. If FreeLoom is already checked in System Settings, remove (−) and re-add it, then click Restart App."
                    return
                }
                await self.refreshPermissionsLive()
                await self.refreshDevices()
                self.proceedWithCountdownOrCapture()
                return
            }

            self.proceedWithCountdownOrCapture()
        }
    }

    private func proceedWithCountdownOrCapture() {
        guard recordingState == .idle else { return }
        if useCountdown {
            countdownTask?.cancel()
            countdownTask = Task { [weak self] in
                guard let self else { return }
                for count in stride(from: 3, through: 1, by: -1) {
                    if Task.isCancelled { return }
                    self.recordingState = .countdown(count)
                    try? await Task.sleep(for: .seconds(1))
                }
                if Task.isCancelled { return }
                await self.beginCaptureSession()
            }
        } else {
            Task { await beginCaptureSession() }
        }
    }

    public func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        if case .countdown = recordingState {
            recordingState = .idle
        }
    }

    public func togglePause() {
        switch recordingState {
        case .recording:
            compositor?.setPaused(true)
            if let start = activeRecordingStartDate {
                accumulatedActiveDuration += Date().timeIntervalSince(start)
                activeRecordingStartDate = nil
            }
            stopElapsedTimer()
            recordingState = .paused

        case .paused:
            compositor?.setPaused(false)
            activeRecordingStartDate = Date()
            startElapsedTimer()
            recordingState = .recording

        default:
            break
        }
    }

    public func stopRecording() {
        guard recordingState == .recording || recordingState == .paused else { return }
        if case .recording = recordingState, let start = activeRecordingStartDate {
            accumulatedActiveDuration += Date().timeIntervalSince(start)
            activeRecordingStartDate = nil
        }
        stopElapsedTimer()
        recordingState = .saving

        let activeCompositor = compositor
        compositor = nil
        let recordedDuration = accumulatedActiveDuration

        Task { [weak self] in
            guard let self else { return }
            await self.screenService.stopCapture()

            guard let activeCompositor else {
                self.recordingState = .idle
                return
            }

            do {
                let outputURL = try await activeCompositor.finishWriting()
                let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
                let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

                let asset = AVURLAsset(url: outputURL)
                let cmDuration = try? await asset.load(.duration)
                let finalDuration = cmDuration.map { CMTimeGetSeconds($0) }
                    .flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? recordedDuration

                self.lastSavedRecording = SavedRecordingInfo(
                    url: outputURL,
                    duration: finalDuration,
                    fileSizeBytes: sizeBytes
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }

            self.elapsedSeconds = 0
            self.accumulatedActiveDuration = 0
            self.recordingState = .idle
        }
    }

    public func discardRecording() {
        if case .countdown = recordingState {
            cancelCountdown()
            return
        }
        guard recordingState.isActiveSession else { return }
        stopElapsedTimer()
        let activeCompositor = compositor
        compositor = nil

        Task { [weak self] in
            await self?.screenService.stopCapture()
            activeCompositor?.cancelWriting()
            self?.elapsedSeconds = 0
            self?.accumulatedActiveDuration = 0
            self?.activeRecordingStartDate = nil
            self?.recordingState = .idle
        }
    }

    // MARK: - Internal Setup & Helpers

    private func beginCaptureSession() async {
        if enableMicrophone && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await PermissionsManager.requestMicrophoneAccess()
        }
        refreshPermissions()
        await refreshDevices()
        guard let display = selectedDisplay else {
            errorMessage = "No display available to record."
            recordingState = .idle
            return
        }

        let outputSize = VideoCompositor.recommendedOutputSize(forDisplaySize: display.size)
        let outputURL = OutputPathGenerator.makeDesktopMP4URL()

        let micEnabled = enableMicrophone && permissions.microphone && (selectedMicrophoneID != nil)
        if micEnabled {
            cameraService.startAudio(microphoneID: selectedMicrophoneID)
        }
        if enableMicrophone && !permissions.microphone {
            errorMessage = "Microphone permission is off in System Settings — recording without mic audio."
        }
        let newCompositor = VideoCompositor(
            outputURL: outputURL,
            outputSize: outputSize,
            fps: 30,
            initialMode: captureMode,
            initialLayout: currentBubbleLayout,
            mirrorCamera: mirrorCamera
        )

        newCompositor.onMicLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.micLevel = level
            }
        }
        newCompositor.onWriterError = { [weak self] err in
            Task { @MainActor [weak self] in
                self?.errorMessage = err.localizedDescription
            }
        }

        do {
            try newCompositor.startWriting(
                enableMicrophone: micEnabled,
                enableSystemAudio: captureSystemAudio
            )
            self.compositor = newCompositor

            try await screenService.startCapture(
                displayID: display.id,
                outputSize: outputSize,
                fps: 30,
                captureSystemAudio: captureSystemAudio
            )

            accumulatedActiveDuration = 0
            elapsedSeconds = 0
            activeRecordingStartDate = Date()
            recordingState = .recording
            startElapsedTimer()
        } catch {
            await screenService.stopCapture()
            newCompositor.cancelWriting()
            self.compositor = nil
            self.recordingState = .idle
            if PermissionsManager.isScreenCaptureDeniedError(error) {
                self.permissions.screenRecording = false
                self.errorMessage = "Screen Recording permission isn't active for this build. In System Settings -> Screen Recording, remove (−) and re-enable FreeLoom, then click Restart App."
            } else {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func setupCallbacks() {
        let box = compositorBox

        cameraService.onVideoFrame = { buffer in
            box.get()?.updateCameraFrame(buffer)
        }

        cameraService.onAudioBuffer = { [weak self] sampleBuffer in
            if let comp = box.get() {
                comp.handleMicrophoneSampleBuffer(sampleBuffer)
            } else {
                let samples = AudioMixer.extractInterleavedStereoFloat32(from: sampleBuffer)
                if !samples.isEmpty {
                    let level = AudioMixer.computeRMS(samples)
                    Task { @MainActor [weak self] in
                        self?.micLevel = level
                    }
                }
            }
        }

        screenService.onScreenFrame = { buffer in
            box.get()?.updateScreenFrame(buffer)
        }

        screenService.onSystemAudio = { sampleBuffer in
            box.get()?.handleSystemAudioSampleBuffer(sampleBuffer)
        }

        screenService.onStreamError = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, self.recordingState.isActiveSession else { return }
                self.errorMessage = "Screen stream stopped: \(error.localizedDescription)"
                self.stopRecording()
            }
        }
    }

    private func updateCaptureDevices() {
        cameraService.updateDevices(
            cameraID: selectedCameraID,
            microphoneID: enableMicrophone ? selectedMicrophoneID : nil
        )
    }

    private func registerNotifications() {
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refreshDevices() }
            }
        )
        observers.append(
            nc.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refreshDevices() }
            }
        )
        observers.append(
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.refreshPermissionsLive()
                    await self.refreshDevices()
                    self.cameraService.updateDevices(
                        cameraID: self.selectedCameraID,
                        microphoneID: self.enableMicrophone ? self.selectedMicrophoneID : nil
                    )
                }
            }
        )
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let start = self.activeRecordingStartDate {
                    self.elapsedSeconds = self.accumulatedActiveDuration + Date().timeIntervalSince(start)
                }
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }
}
