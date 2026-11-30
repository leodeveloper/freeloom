import AppKit
import Combine
import SwiftUI

private struct MicLevelBars: View {
    let level: Float
    let enabled: Bool

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<4, id: \.self) { index in
                let threshold = Float(index + 1) * 0.2
                let active = enabled && level >= threshold
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(active ? Color.green : Color.white.opacity(0.22))
                    .frame(width: 3, height: CGFloat(6 + index * 3))
            }
        }
        .frame(height: 16, alignment: .bottom)
        .animation(.linear(duration: 0.08), value: level)
    }
}

@MainActor
private final class ControlBarUIState: ObservableObject {
    @Published var showSettingsPopover = false
    @Published var confirmDiscard = false
    @Published var dismissedPermissionBanner = false
}

private struct ControlBarView: View {
    @ObservedObject var coordinator: RecordingCoordinator
    @ObservedObject var uiState: ControlBarUIState

    private var needsAnyPermission: Bool {
        !coordinator.permissions.screenRecording || !coordinator.permissions.camera || !coordinator.permissions.microphone
    }

    var body: some View {
        VStack(spacing: 8) {
            if let error = coordinator.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.yellow)
                    Text(error)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !coordinator.permissions.screenRecording {
                        Button("Open Settings") {
                            PermissionsManager.openScreenRecordingSettings()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .controlSize(.small)

                        Button("Restart App") {
                            PermissionsManager.relaunchApp()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else if !coordinator.permissions.microphone {
                        Button("Open Mic Settings") {
                            PermissionsManager.openMicrophoneSettings()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .controlSize(.small)
                    }
                    Button {
                        coordinator.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: 620)
                .background(Color.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.yellow.opacity(0.45), lineWidth: 1))
            } else if needsAnyPermission && !uiState.dismissedPermissionBanner && coordinator.recordingState == .idle {
                permissionBanner
            }

            mainDock
        }
        .padding(10)
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .foregroundColor(.orange)
            Text(permissionPromptText)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.white.opacity(0.95))

            Spacer(minLength: 6)

            if !coordinator.permissions.screenRecording {
                Button("Allow Screen") {
                    PermissionsManager.requestScreenRecordingAccess()
                    PermissionsManager.openScreenRecordingSettings()
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)

                Button("Restart App") {
                    PermissionsManager.relaunchApp()
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if !coordinator.permissions.camera || !coordinator.permissions.microphone {
                Button("Allow Cam/Mic") {
                    Task { await coordinator.requestAllPermissions() }
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                uiState.dismissedPermissionBanner = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white.opacity(0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.82), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 1))
    }

    private var permissionPromptText: String {
        var missing: [String] = []
        if !coordinator.permissions.screenRecording { missing.append("Screen Recording") }
        if !coordinator.permissions.camera { missing.append("Camera") }
        if !coordinator.permissions.microphone { missing.append("Microphone") }
        return "Permissions needed: \(missing.joined(separator: ", "))"
    }

    @ViewBuilder
    private var mainDock: some View {
        HStack(spacing: 10) {
            switch coordinator.recordingState {
            case .idle:
                idleControls
            case .countdown(let remaining):
                countdownControls(remaining: remaining)
            case .recording, .paused:
                activeRecordingControls
            case .saving:
                savingControls
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThickMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.4), radius: 14, x: 0, y: 6)
    }

    private var idleControls: some View {
        HStack(spacing: 10) {
            // App badge
            HStack(spacing: 6) {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.43, green: 0.35, blue: 0.98), Color(red: 0.96, green: 0.28, blue: 0.42)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 10, height: 10)
                Text("FreeLoom")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.white)
            }
            .padding(.trailing, 2)

            // Mode switcher
            HStack(spacing: 2) {
                ForEach(CaptureMode.allCases, id: \.self) { mode in
                    Button {
                        coordinator.setCaptureMode(mode)
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(coordinator.captureMode == mode ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                coordinator.captureMode == mode ? Color.white : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.1), in: Capsule())

            // Mic quick toggle + live level
            Button {
                coordinator.enableMicrophone.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: coordinator.enableMicrophone ? "mic.fill" : "mic.slash.fill")
                        .font(.system(size: 12))
                        .foregroundColor(coordinator.enableMicrophone ? .white : .red.opacity(0.9))
                    MicLevelBars(level: coordinator.micLevel, enabled: coordinator.enableMicrophone)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.1), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(coordinator.enableMicrophone ? "Mute microphone" : "Enable microphone")

            // Settings popover
            Button {
                uiState.showSettingsPopover.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $uiState.showSettingsPopover, arrowEdge: .top) {
                SettingsPopoverView(coordinator: coordinator)
            }

            // Record button
            Button {
                coordinator.startRecordingFlow()
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                    Text("Record")
                        .font(.system(size: 12.5, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 15)
                .padding(.vertical, 7)
                .background(Color(red: 0.94, green: 0.25, blue: 0.28), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func countdownControls(remaining: Int) -> some View {
        HStack(spacing: 12) {
            Text("Recording starts in \(remaining)…")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundColor(.white)

            Button("Cancel") {
                coordinator.cancelCountdown()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.16), in: Capsule())
            .buttonStyle(.plain)
        }
    }

    private var activeRecordingControls: some View {
        HStack(spacing: 10) {
            // Timer + Live Status
            HStack(spacing: 7) {
                Circle()
                    .fill(coordinator.recordingState == .paused ? Color.orange : Color(red: 1.0, green: 0.28, blue: 0.31))
                    .frame(width: 9, height: 9)
                Text(formatTime(coordinator.elapsedSeconds))
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .foregroundColor(.white)
                if coordinator.recordingState == .paused {
                    Text("PAUSED")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                }
            }

            MicLevelBars(level: coordinator.micLevel, enabled: coordinator.enableMicrophone)

            Divider()
                .frame(height: 18)
                .overlay(Color.white.opacity(0.2))

            // Mode switcher while recording!
            Button {
                coordinator.toggleCaptureMode()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: coordinator.captureMode == .cameraOnly
                          ? "macwindow.and.cursorarrow"
                          : "person.crop.rectangle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(coordinator.captureMode == .cameraOnly
                         ? "Back to Screen + Face"
                         : "Face Only")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    coordinator.captureMode == .cameraOnly
                        ? Color.indigo
                        : Color.white.opacity(0.14),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)

            // Pause / Resume
            Button {
                coordinator.togglePause()
            } label: {
                Image(systemName: coordinator.recordingState == .paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help(coordinator.recordingState == .paused ? "Resume recording" : "Pause recording")

            // Stop & Save MP4
            Button {
                uiState.confirmDiscard = false
                coordinator.stopRecording()
            } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                    Text("Stop & Save")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(red: 0.94, green: 0.25, blue: 0.28), in: Capsule())
            }
            .buttonStyle(.plain)

            // Discard guard
            if uiState.confirmDiscard {
                Button("Discard?") {
                    uiState.confirmDiscard = false
                    coordinator.discardRecording()
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.red.opacity(0.18), in: Capsule())
                .buttonStyle(.plain)

                Button {
                    uiState.confirmDiscard = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    uiState.confirmDiscard = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.72))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Discard recording")
            }
        }
    }

    private var savingControls: some View {
        HStack(spacing: 10) {
            ProgressView()
                .scaleEffect(0.65)
                .colorScheme(.dark)
            Text("Saving MP4 to Desktop…")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 6)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }
}

private struct SettingsPopoverView: View {
    @ObservedObject var coordinator: RecordingCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recording Setup")
                .font(.headline)

            if coordinator.displays.count > 1 {
                Picker("Display", selection: $coordinator.selectedDisplayID) {
                    ForEach(coordinator.displays) { display in
                        Text(display.name).tag(Optional(display.id))
                    }
                }
            }

            Picker("Camera", selection: $coordinator.selectedCameraID) {
                if coordinator.cameras.isEmpty {
                    Text("No Camera Found").tag(Optional<String>.none)
                } else {
                    ForEach(coordinator.cameras) { cam in
                        Text(cam.name).tag(Optional(cam.id))
                    }
                }
            }

            Picker("Microphone", selection: $coordinator.selectedMicrophoneID) {
                if coordinator.microphones.isEmpty {
                    Text("No Microphone Found").tag(Optional<String>.none)
                } else {
                    ForEach(coordinator.microphones) { mic in
                        Text(mic.name).tag(Optional(mic.id))
                    }
                }
            }

            Divider()

            Toggle("Record Microphone", isOn: $coordinator.enableMicrophone)
            Toggle("Record System Audio", isOn: $coordinator.captureSystemAudio)
            Toggle("Mirror Camera", isOn: $coordinator.mirrorCamera)
            Toggle("3-Second Countdown", isOn: $coordinator.useCountdown)

            HStack {
                Text("Circle Size")
                Spacer()
                Picker("", selection: $coordinator.bubbleSize) {
                    ForEach(BubbleSize.allCases) { size in
                        Text(size.label).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
            }

            Divider()

            HStack {
                Text("Saves as .mp4 to Desktop")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("Refresh Devices") {
                    Task { await coordinator.refreshDevices() }
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 310)
    }
}

@MainActor
public final class ControlBarPanelController {
    private let panel: FloatingPanel
    private unowned let coordinator: RecordingCoordinator
    private let uiState = ControlBarUIState()
    private var cancellables: Set<AnyCancellable> = []

    public init(coordinator: RecordingCoordinator) {
        self.coordinator = coordinator

        let panel = FloatingPanel(
            contentRect: NSRect(x: 300, y: 40, width: 620, height: 110),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        self.panel = panel

        let hostingView = NSHostingView(rootView: ControlBarView(coordinator: coordinator, uiState: uiState))
        panel.contentView = hostingView

        positionAtBottomCenter()
        panel.orderFrontRegardless()

        Publishers.CombineLatest4(
            coordinator.$recordingState,
            coordinator.$errorMessage,
            coordinator.$permissions,
            coordinator.$captureMode
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            DispatchQueue.main.async {
                self?.resizeToFitContent()
            }
        }
        .store(in: &cancellables)

        uiState.$dismissedPermissionBanner
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.resizeToFitContent()
                }
            }
            .store(in: &cancellables)
    }

    public func show() {
        resizeToFitContent()
        panel.orderFrontRegardless()
    }

    public func toggleVisibility() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    public var isVisible: Bool {
        panel.isVisible
    }

    private func positionAtBottomCenter() {
        resizeToFitContent()
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = screenFrame.midX - panel.frame.width / 2
        let originY = screenFrame.minY + 18
        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func resizeToFitContent() {
        guard let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fitting = contentView.fittingSize
        guard fitting.width > 10, fitting.height > 10 else { return }

        var frame = panel.frame
        let centerX = frame.midX
        frame.size = fitting
        frame.origin.x = centerX - fitting.width / 2
        panel.setFrame(frame, display: true)
    }
}
