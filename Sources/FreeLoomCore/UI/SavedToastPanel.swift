import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
private final class SavedToastUIState: ObservableObject {
    @Published var thumbnail: NSImage?
}

private struct SavedToastView: View {
    let info: SavedRecordingInfo
    @ObservedObject var uiState: SavedToastUIState
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 96, height: 60)

                    if let thumbnail = uiState.thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 96, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Image(systemName: "film")
                            .font(.system(size: 20))
                            .foregroundColor(.white.opacity(0.75))
                    }

                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(.white.opacity(0.92))
                        .shadow(radius: 4)
                }
                .onTapGesture {
                    NSWorkspace.shared.open(info.url)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Label("Saved MP4 to Desktop", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Color(red: 0.35, green: 0.92, blue: 0.56))
                        Spacer()
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                    }

                    Text(info.url.lastPathComponent)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("\(info.formattedDuration) • \(info.formattedSize)")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.65))
                }
            }

            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.open(info.url)
                } label: {
                    Label("Play MP4", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.indigo, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundColor(.white)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([info.url])
                } label: {
                    Label("Show in Finder", systemImage: "folder.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundColor(.white)
            }
        }
        .padding(12)
        .frame(width: 340)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.42), radius: 16, x: 0, y: 6)
        .padding(10)
        .task(id: info.id) {
            uiState.thumbnail = await generateThumbnail(for: info.url)
        }
    }

    private func generateThumbnail(for url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 150)

        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: CMTime(seconds: 0.2, preferredTimescale: 600)) { cgImage, _, _ in
                if let cgImage {
                    continuation.resume(returning: NSImage(cgImage: cgImage, size: .zero))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

@MainActor
public final class SavedToastPanelController {
    private let panel: FloatingPanel
    private unowned let coordinator: RecordingCoordinator
    private var cancellable: AnyCancellable?

    public init(coordinator: RecordingCoordinator) {
        self.coordinator = coordinator

        let panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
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

        cancellable = coordinator.$lastSavedRecording
            .receive(on: RunLoop.main)
            .sink { [weak self] info in
                if let info {
                    self?.show(info: info)
                } else {
                    self?.hide()
                }
            }
    }

    private func show(info: SavedRecordingInfo) {
        let uiState = SavedToastUIState()
        let view = SavedToastView(info: info, uiState: uiState) { [weak self] in
            self?.coordinator.lastSavedRecording = nil
        }
        panel.contentView = NSHostingView(rootView: view)
        panel.contentView?.layoutSubtreeIfNeeded()
        if let fitting = panel.contentView?.fittingSize {
            var frame = panel.frame
            frame.size = fitting
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            frame.origin = NSPoint(x: visible.maxX - fitting.width - 18, y: visible.maxY - fitting.height - 18)
            panel.setFrame(frame, display: true)
        }
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel.orderOut(nil)
    }
}
