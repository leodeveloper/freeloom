import CoreGraphics
import Foundation

public enum CaptureMode: String, Codable, Equatable, CaseIterable {
    case screenAndCamera
    case cameraOnly

    public var label: String {
        switch self {
        case .screenAndCamera: return "Screen + Face"
        case .cameraOnly: return "Face Only"
        }
    }
}

public enum BubbleSize: String, Codable, CaseIterable, Identifiable {
    case small
    case medium
    case large

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .small: return "S"
        case .medium: return "M"
        case .large: return "L"
        }
    }

    public var diameter: CGFloat {
        switch self {
        case .small: return 130
        case .medium: return 175
        case .large: return 235
        }
    }
}

public enum CameraOnlyPreviewSize: String, Codable, CaseIterable {
    case compact
    case expanded

    public var dimensions: CGSize {
        switch self {
        case .compact: return CGSize(width: 440, height: 248)
        case .expanded: return CGSize(width: 680, height: 382)
        }
    }
}

public enum RecordingState: Equatable {
    case idle
    case countdown(Int)
    case recording
    case paused
    case saving

    public var isActiveSession: Bool {
        switch self {
        case .recording, .paused:
            return true
        case .idle, .countdown, .saving:
            return false
        }
    }
}

public struct DisplayOption: Identifiable, Equatable, Hashable {
    public let id: CGDirectDisplayID
    public let name: String
    public let size: CGSize
    public let frame: CGRect

    public init(id: CGDirectDisplayID, name: String, size: CGSize, frame: CGRect) {
        self.id = id
        self.name = name
        self.size = size
        self.frame = frame
    }
}

public struct DeviceOption: Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct PermissionStatus: Equatable {
    public var screenRecording: Bool
    public var camera: Bool
    public var microphone: Bool

    public init(screenRecording: Bool = false, camera: Bool = false, microphone: Bool = false) {
        self.screenRecording = screenRecording
        self.camera = camera
        self.microphone = microphone
    }

    public var canRecordScreenAndCamera: Bool {
        screenRecording
    }
}

/// Normalized placement of the circular camera bubble relative to the recorded display.
/// Origin is bottom-left (matching AppKit screen coordinates and CoreImage coordinates).
public struct NormalizedBubbleLayout: Equatable {
    public var centerX: CGFloat
    public var centerY: CGFloat
    public var diameterRatioToHeight: CGFloat

    public init(centerX: CGFloat = 0.08, centerY: CGFloat = 0.14, diameterRatioToHeight: CGFloat = 0.19) {
        self.centerX = min(max(centerX, 0.05), 0.95)
        self.centerY = min(max(centerY, 0.05), 0.95)
        self.diameterRatioToHeight = min(max(diameterRatioToHeight, 0.08), 0.55)
    }
}

public struct SavedRecordingInfo: Equatable, Identifiable {
    public let id = UUID()
    public let url: URL
    public let duration: TimeInterval
    public let fileSizeBytes: Int64
    public let createdAt: Date

    public init(url: URL, duration: TimeInterval, fileSizeBytes: Int64, createdAt: Date = Date()) {
        self.url = url
        self.duration = duration
        self.fileSizeBytes = fileSizeBytes
        self.createdAt = createdAt
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var formattedDuration: String {
        let totalSeconds = max(0, Int(duration.rounded()))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

public enum OutputPathGenerator {
    public static func desktopDirectory() -> URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    public static func makeDesktopMP4URL(
        in directory: URL = desktopDirectory(),
        date: Date = Date(),
        fileManager: FileManager = .default
    ) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let baseName = "FreeLoom Recording \(formatter.string(from: date))"

        var candidate = directory.appendingPathComponent("\(baseName).mp4")
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName) (\(counter)).mp4")
            counter += 1
        }
        return candidate
    }
}
