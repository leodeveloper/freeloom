import AppKit
import AVFoundation
import Foundation
@preconcurrency import ScreenCaptureKit

public final class DeviceDiscoveryService {
    public init() {}

    public func availableCameras() -> [DeviceOption] {
        var deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .external,
            .continuityCamera
        ]
        if #available(macOS 13.0, *) {
            deviceTypes.append(.deskViewCamera)
        }
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    public func availableMicrophones() -> [DeviceOption] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        return session.devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    private struct ScreenInfo: Sendable {
        let id: CGDirectDisplayID
        let name: String
        let frame: CGRect
        let scale: CGFloat
    }

    @MainActor
    private func currentScreenInfos() -> [ScreenInfo] {
        NSScreen.screens.enumerated().compactMap { index, screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else {
                return nil
            }
            let name = screen.localizedName.isEmpty ? "Display \(index + 1)" : screen.localizedName
            return ScreenInfo(id: id, name: name, frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }

    public func availableDisplays() async -> [DisplayOption] {
        let screenInfos = await currentScreenInfos()
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return content.displays.enumerated().map { index, display in
                let matched = screenInfos.first { $0.id == display.displayID }
                let name = matched?.name ?? "Display \(index + 1)"
                let frame = matched?.frame ?? display.frame
                let size = CGSize(width: CGFloat(display.width), height: CGFloat(display.height))
                return DisplayOption(id: display.displayID, name: name, size: size, frame: frame)
            }
        } catch {
            // Fallback to NSScreen if Screen Recording permission is not yet granted.
            return screenInfos.map { info in
                let pixelSize = CGSize(width: info.frame.width * info.scale, height: info.frame.height * info.scale)
                return DisplayOption(id: info.id, name: info.name, size: pixelSize, frame: info.frame)
            }
        }
    }
}
