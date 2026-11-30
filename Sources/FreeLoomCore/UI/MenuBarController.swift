import AppKit
import Combine

@MainActor
public final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private unowned let coordinator: RecordingCoordinator
    private let onShowControls: () -> Void
    private var cancellables: Set<AnyCancellable> = []

    private let startStopItem = NSMenuItem(title: "Start Recording", action: #selector(handleStartStop), keyEquivalent: "r")
    private let modeToggleItem = NSMenuItem(title: "Switch to Face Only", action: #selector(handleToggleMode), keyEquivalent: "c")
    private let pauseResumeItem = NSMenuItem(title: "Pause Recording", action: #selector(handlePauseResume), keyEquivalent: "p")

    public init(coordinator: RecordingCoordinator, onShowControls: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onShowControls = onShowControls
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setupMenu()
        bindState()
    }

    private func setupMenu() {
        let menu = NSMenu()
        startStopItem.target = self
        startStopItem.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(startStopItem)

        pauseResumeItem.target = self
        pauseResumeItem.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(pauseResumeItem)

        modeToggleItem.target = self
        modeToggleItem.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(modeToggleItem)

        menu.addItem(.separator())

        let showItem = NSMenuItem(title: "Show Controls & Face Bubble", action: #selector(handleShowControls), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        let desktopItem = NSMenuItem(title: "Open Desktop Recordings", action: #selector(handleOpenDesktop), keyEquivalent: "")
        desktopItem.target = self
        menu.addItem(desktopItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit FreeLoom", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func bindState() {
        Publishers.CombineLatest3(
            coordinator.$recordingState,
            coordinator.$captureMode,
            coordinator.$elapsedSeconds
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] state, mode, elapsed in
            self?.refreshUI(state: state, mode: mode, elapsed: elapsed)
        }
        .store(in: &cancellables)
    }

    private func refreshUI(state: RecordingState, mode: CaptureMode, elapsed: TimeInterval) {
        if let button = statusItem.button {
            switch state {
            case .recording:
                let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
                image?.isTemplate = false
                button.image = image
                button.contentTintColor = .systemRed
                button.title = " \(formatShortTime(elapsed))"
            case .paused:
                let image = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: "Paused")
                button.image = image
                button.contentTintColor = .systemOrange
                button.title = " \(formatShortTime(elapsed))"
            case .countdown(let n):
                button.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Starting")
                button.contentTintColor = nil
                button.title = " \(n)"
            case .saving:
                button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Saving")
                button.contentTintColor = nil
                button.title = " Saving"
            case .idle:
                button.image = NSImage(systemSymbolName: "video.circle.fill", accessibilityDescription: "FreeLoom")
                button.contentTintColor = nil
                button.title = ""
            }
        }

        switch state {
        case .idle:
            startStopItem.title = "Start Recording"
            startStopItem.isEnabled = true
            pauseResumeItem.isHidden = true
        case .countdown:
            startStopItem.title = "Cancel Countdown"
            startStopItem.isEnabled = true
            pauseResumeItem.isHidden = true
        case .recording:
            startStopItem.title = "Stop & Save MP4"
            startStopItem.isEnabled = true
            pauseResumeItem.title = "Pause Recording"
            pauseResumeItem.isHidden = false
        case .paused:
            startStopItem.title = "Stop & Save MP4"
            startStopItem.isEnabled = true
            pauseResumeItem.title = "Resume Recording"
            pauseResumeItem.isHidden = false
        case .saving:
            startStopItem.title = "Saving MP4…"
            startStopItem.isEnabled = false
            pauseResumeItem.isHidden = true
        }

        modeToggleItem.title = (mode == .screenAndCamera)
            ? "Switch to Face Only"
            : "Back to Screen + Face"
    }

    @objc private func handleStartStop() {
        switch coordinator.recordingState {
        case .idle:
            coordinator.startRecordingFlow()
        case .countdown:
            coordinator.cancelCountdown()
        case .recording, .paused:
            coordinator.stopRecording()
        case .saving:
            break
        }
    }

    @objc private func handleToggleMode() {
        coordinator.toggleCaptureMode()
    }

    @objc private func handlePauseResume() {
        coordinator.togglePause()
    }

    @objc private func handleShowControls() {
        onShowControls()
    }

    @objc private func handleOpenDesktop() {
        NSWorkspace.shared.open(OutputPathGenerator.desktopDirectory())
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }

    private func formatShortTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
