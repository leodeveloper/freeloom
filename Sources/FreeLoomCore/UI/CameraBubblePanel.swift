import AppKit
import AVFoundation
import Combine
import SwiftUI

private enum BubbleLayoutMetrics {
    static let shadowPad: CGFloat = 18
    static let verticalGap: CGFloat = 10
    static let circleModePillHeight: CGFloat = 36
    static let cameraOnlyBarHeight: CGFloat = 48
}

/// AppKit mouse handler distinguishing crisp click (< 4pt movement) from smooth window drag.
private struct DragOrClickSurface: NSViewRepresentable {
    let onClick: () -> Void
    let onDragBy: (CGSize) -> Void
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> DragOrClickNSView {
        let view = DragOrClickNSView()
        view.onClick = onClick
        view.onDragBy = onDragBy
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: DragOrClickNSView, context: Context) {
        nsView.onClick = onClick
        nsView.onDragBy = onDragBy
        nsView.onHoverChanged = onHoverChanged
    }
}

private final class DragOrClickNSView: NSView {
    var onClick: (() -> Void)?
    var onDragBy: ((CGSize) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private var initialMouseScreen: NSPoint = .zero
    private var lastMouseScreen: NSPoint = .zero
    private var didDrag: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        NSCursor.pointingHand.push()
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        NSCursor.pop()
    }

    override func mouseDown(with event: NSEvent) {
        initialMouseScreen = NSEvent.mouseLocation
        lastMouseScreen = initialMouseScreen
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        let totalDx = current.x - initialMouseScreen.x
        let totalDy = current.y - initialMouseScreen.y
        if !didDrag && hypot(totalDx, totalDy) > 4.0 {
            didDrag = true
        }
        if didDrag {
            let delta = CGSize(width: current.x - lastMouseScreen.x, height: current.y - lastMouseScreen.y)
            lastMouseScreen = current
            onDragBy?(delta)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if !didDrag {
            onClick?()
        }
        didDrag = false
    }
}

@MainActor
private final class CameraBubbleUIState: ObservableObject {
    @Published var isHoveringContainer = false
    @Published var isHoveringSurface = false
}

private struct CameraBubbleView: View {
    @ObservedObject var coordinator: RecordingCoordinator
    @ObservedObject var uiState: CameraBubbleUIState
    let onDragBy: (CGSize) -> Void

    private var showHoverControls: Bool {
        uiState.isHoveringContainer || uiState.isHoveringSurface
    }

    private var isActivelyRecording: Bool {
        coordinator.recordingState == .recording
    }

    var body: some View {
        Group {
            if coordinator.captureMode == .screenAndCamera {
                circleModeBody
            } else {
                cameraOnlyModeBody
            }
        }
        .padding(BubbleLayoutMetrics.shadowPad)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                uiState.isHoveringContainer = hovering
            }
        }
    }

    private var circleModeBody: some View {
        let d = coordinator.bubbleSize.diameter
        return VStack(spacing: BubbleLayoutMetrics.verticalGap) {
            ZStack {
                if coordinator.permissions.camera && !coordinator.cameras.isEmpty {
                    CameraPreviewLayerView(
                        session: coordinator.cameraService.session,
                        isMirrored: coordinator.mirrorCamera
                    )
                    .allowsHitTesting(false)
                } else {
                    cameraUnavailablePlaceholder
                        .allowsHitTesting(false)
                }

                DragOrClickSurface(
                    onClick: {
                        coordinator.setCaptureMode(.cameraOnly)
                    },
                    onDragBy: onDragBy,
                    onHoverChanged: { hovering in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            uiState.isHoveringSurface = hovering
                        }
                    }
                )

                // Outer ring & status overlay
                Circle()
                    .strokeBorder(
                        isActivelyRecording
                            ? Color(red: 1.0, green: 0.31, blue: 0.34)
                            : Color.white.opacity(0.92),
                        lineWidth: isActivelyRecording ? 3.5 : 2.8
                    )
                    .allowsHitTesting(false)

                if showHoverControls {
                    VStack {
                        Spacer()
                        Text("Click for Face Only")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.68), in: Capsule())
                            .padding(.bottom, 12)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(width: d, height: d)
            .clipShape(Circle())
            .shadow(color: Color.black.opacity(0.38), radius: 12, x: 0, y: 4)

            // Hover size & switch pill directly beneath the circle
            HStack(spacing: 6) {
                ForEach(BubbleSize.allCases) { size in
                    Button {
                        coordinator.bubbleSize = size
                    } label: {
                        Text(size.label)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(coordinator.bubbleSize == size ? .black : .white.opacity(0.88))
                            .frame(width: 24, height: 24)
                            .background(
                                coordinator.bubbleSize == size
                                    ? Color.white
                                    : Color.white.opacity(0.14),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                    .frame(height: 14)
                    .overlay(Color.white.opacity(0.25))

                Button {
                    coordinator.setCaptureMode(.cameraOnly)
                } label: {
                    Label("Face Only", systemImage: "person.crop.rectangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.indigo.opacity(0.85), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.ultraThickMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 3)
            .frame(height: BubbleLayoutMetrics.circleModePillHeight)
            .opacity(showHoverControls ? 1 : 0)
            .allowsHitTesting(showHoverControls)
        }
    }

    private var cameraOnlyModeBody: some View {
        let dims = coordinator.cameraOnlyPreviewSize.dimensions
        return VStack(spacing: BubbleLayoutMetrics.verticalGap) {
            ZStack {
                if coordinator.permissions.camera && !coordinator.cameras.isEmpty {
                    CameraPreviewLayerView(
                        session: coordinator.cameraService.session,
                        isMirrored: coordinator.mirrorCamera
                    )
                    .allowsHitTesting(false)
                } else {
                    cameraUnavailablePlaceholder
                        .allowsHitTesting(false)
                }

                DragOrClickSurface(
                    onClick: {
                        coordinator.setCaptureMode(.screenAndCamera)
                    },
                    onDragBy: onDragBy,
                    onHoverChanged: { hovering in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            uiState.isHoveringSurface = hovering
                        }
                    }
                )

                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isActivelyRecording
                            ? Color(red: 1.0, green: 0.31, blue: 0.34)
                            : Color.white.opacity(0.35),
                        lineWidth: isActivelyRecording ? 3.0 : 1.5
                    )
                    .allowsHitTesting(false)

                VStack {
                    HStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isActivelyRecording ? Color.red : Color.indigo)
                                .frame(width: 8, height: 8)
                            Text(isActivelyRecording ? "RECORDING FACE ONLY" : "FACE ONLY PREVIEW")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(0.4)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.62), in: Capsule())

                        Spacer()
                    }
                    .padding(12)

                    Spacer()

                    if uiState.isHoveringSurface {
                        Text("Drag to move • Click preview or button below for Screen + Face")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.66), in: Capsule())
                            .padding(.bottom, 10)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(width: dims.width, height: dims.height)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: Color.black.opacity(0.42), radius: 14, x: 0, y: 6)

            // Always-visible action bar with prominent "Back to Screen + Face" control
            HStack(spacing: 10) {
                Button {
                    coordinator.setCaptureMode(.screenAndCamera)
                } label: {
                    Label("Back to Screen + Face", systemImage: "macwindow.and.cursorarrow")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            LinearGradient(
                                colors: [Color(red: 0.39, green: 0.35, blue: 0.96), Color(red: 0.56, green: 0.32, blue: 0.95)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Button {
                    coordinator.toggleCameraOnlyPreviewSize()
                } label: {
                    Image(systemName: coordinator.cameraOnlyPreviewSize == .compact
                          ? "arrow.up.left.and.arrow.down.right"
                          : "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .help(coordinator.cameraOnlyPreviewSize == .compact ? "Larger preview" : "Compact preview")

                if coordinator.recordingState.isActiveSession {
                    Button {
                        coordinator.togglePause()
                    } label: {
                        Image(systemName: coordinator.recordingState == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        coordinator.stopRecording()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color(red: 0.94, green: 0.25, blue: 0.28), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThickMaterial, in: Capsule())
            .environment(\.colorScheme, .dark)
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 4)
            .frame(height: BubbleLayoutMetrics.cameraOnlyBarHeight)
        }
    }

    private var cameraUnavailablePlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.16, blue: 0.22), Color(red: 0.08, green: 0.09, blue: 0.13)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 6) {
                Image(systemName: "video.slash.fill")
                    .font(.system(size: 26))
                    .foregroundColor(.white.opacity(0.75))
                Text(coordinator.permissions.camera ? "No Camera" : "Camera Off")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.75))
            }
        }
    }
}

@MainActor
public final class CameraBubblePanelController {
    private let panel: FloatingPanel
    private unowned let coordinator: RecordingCoordinator
    private let uiState = CameraBubbleUIState()
    private var savedCircleCenter: CGPoint?
    private var savedCameraOnlyCenter: CGPoint?
    private var cancellables: Set<AnyCancellable> = []

    public init(coordinator: RecordingCoordinator) {
        self.coordinator = coordinator

        let panel = FloatingPanel(
            contentRect: NSRect(x: 40, y: 40, width: 220, height: 260),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        self.panel = panel

        let rootView = CameraBubbleView(coordinator: coordinator, uiState: uiState) { [weak self] delta in
            self?.movePanel(by: delta)
        }
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        panel.contentView = hostingView

        Publishers.CombineLatest4(
            coordinator.$captureMode,
            coordinator.$bubbleSize,
            coordinator.$cameraOnlyPreviewSize,
            coordinator.$selectedDisplayID
        )
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _, _ in
            self?.syncLayout(animated: true)
        }
        .store(in: &cancellables)

        positionInitialCircle()
        panel.orderFrontRegardless()
    }

    public func syncLayout(animated: Bool) {
        let screenFrame = activeVisibleFrame()
        let pad = BubbleLayoutMetrics.shadowPad
        let gap = BubbleLayoutMetrics.verticalGap

        let targetFrame: NSRect
        if coordinator.captureMode == .screenAndCamera {
            let d = coordinator.bubbleSize.diameter
            let width = d + pad * 2
            let height = pad + d + gap + BubbleLayoutMetrics.circleModePillHeight + pad

            let defaultCenter = CGPoint(
                x: screenFrame.minX + 36 + d / 2,
                y: screenFrame.minY + 96 + d / 2
            )
            let center = savedCircleCenter ?? defaultCenter
            let originX = center.x - pad - d / 2
            let originY = center.y - pad - BubbleLayoutMetrics.circleModePillHeight - gap - d / 2
            targetFrame = clampedFrame(
                NSRect(x: originX, y: originY, width: width, height: height),
                inside: screenFrame
            )
        } else {
            let dims = coordinator.cameraOnlyPreviewSize.dimensions
            let width = dims.width + pad * 2
            let height = pad + dims.height + gap + BubbleLayoutMetrics.cameraOnlyBarHeight + pad

            let defaultCenter = CGPoint(x: screenFrame.midX, y: screenFrame.midY)
            let center = savedCameraOnlyCenter ?? defaultCenter
            let originX = center.x - width / 2
            let originY = center.y - height / 2
            targetFrame = clampedFrame(
                NSRect(x: originX, y: originY, width: width, height: height),
                inside: screenFrame
            )
        }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }

        if coordinator.captureMode == .screenAndCamera {
            let circleRect = currentCircleScreenRect(from: targetFrame)
            savedCircleCenter = CGPoint(x: circleRect.midX, y: circleRect.midY)
            coordinator.updateBubbleLayout(bubbleCircleFrameInScreen: circleRect)
        }
    }

    public func show() {
        panel.orderFrontRegardless()
    }

    private func positionInitialCircle() {
        let screenFrame = activeVisibleFrame()
        let d = coordinator.bubbleSize.diameter
        savedCircleCenter = CGPoint(
            x: screenFrame.minX + 40 + d / 2,
            y: screenFrame.minY + 104 + d / 2
        )
        syncLayout(animated: false)
    }

    private func movePanel(by delta: CGSize) {
        let screenFrame = activeVisibleFrame()
        var nextFrame = panel.frame
        nextFrame.origin.x += delta.width
        nextFrame.origin.y += delta.height
        nextFrame = clampedFrame(nextFrame, inside: screenFrame)
        panel.setFrameOrigin(nextFrame.origin)

        if coordinator.captureMode == .screenAndCamera {
            let circleRect = currentCircleScreenRect(from: nextFrame)
            savedCircleCenter = CGPoint(x: circleRect.midX, y: circleRect.midY)
            coordinator.updateBubbleLayout(bubbleCircleFrameInScreen: circleRect)
        } else {
            savedCameraOnlyCenter = CGPoint(x: nextFrame.midX, y: nextFrame.midY)
        }
    }

    private func currentCircleScreenRect(from panelFrame: NSRect) -> CGRect {
        let d = coordinator.bubbleSize.diameter
        let pad = BubbleLayoutMetrics.shadowPad
        let gap = BubbleLayoutMetrics.verticalGap
        return CGRect(
            x: panelFrame.origin.x + pad,
            y: panelFrame.origin.y + pad + BubbleLayoutMetrics.circleModePillHeight + gap,
            width: d,
            height: d
        )
    }

    private func activeVisibleFrame() -> NSRect {
        if let display = coordinator.selectedDisplay,
           let matched = NSScreen.screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
           }) {
            return matched.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func clampedFrame(_ frame: NSRect, inside bounds: NSRect) -> NSRect {
        var result = frame
        let minX = bounds.minX - BubbleLayoutMetrics.shadowPad + 8
        let maxX = bounds.maxX + BubbleLayoutMetrics.shadowPad - result.width - 8
        let minY = bounds.minY - BubbleLayoutMetrics.shadowPad + 8
        let maxY = bounds.maxY + BubbleLayoutMetrics.shadowPad - result.height - 8
        if maxX >= minX {
            result.origin.x = min(max(result.origin.x, minX), maxX)
        }
        if maxY >= minY {
            result.origin.y = min(max(result.origin.y, minY), maxY)
        }
        return result
    }
}
