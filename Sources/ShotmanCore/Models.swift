import CoreGraphics
import Foundation

public enum CaptureTarget: Sendable {
    case fullScreen(displayID: CGDirectDisplayID? = nil)
    case window(id: CGWindowID)
    case area(CGRect)
}

public struct WindowInfo: Codable, Sendable {
    public let id: UInt32
    public let app: String
    public let title: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
}

public struct DisplayInfo: Codable, Sendable {
    public let id: UInt32
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let scale: Double
    public let main: Bool
}

public struct RecordOptions: Sendable {
    public var target: CaptureTarget
    public var fps: Int
    public var mic: Bool
    public var systemAudio: Bool
    public var showsCursor: Bool
    public var output: URL?

    public init(target: CaptureTarget, fps: Int = 30, mic: Bool = false, systemAudio: Bool = false, showsCursor: Bool = true, output: URL? = nil) {
        self.target = target
        self.fps = fps
        self.mic = mic
        self.systemAudio = systemAudio
        self.showsCursor = showsCursor
        self.output = output
    }
}

public enum ShotmanError: Error, CustomStringConvertible {
    case noDisplay
    case displayNotFound(UInt32)
    case windowNotFound(UInt32)
    case badArgument(String)
    case fileExists(String)
    case writeFailed(String)
    case recordingFailed(String)
    case permissionDenied(String)

    public var code: String {
        switch self {
        case .noDisplay: return "no_display"
        case .displayNotFound: return "display_not_found"
        case .windowNotFound: return "window_not_found"
        case .badArgument: return "bad_argument"
        case .fileExists: return "file_exists"
        case .writeFailed: return "write_failed"
        case .recordingFailed: return "recording_failed"
        case .permissionDenied: return "permission_denied"
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .badArgument, .fileExists: return 64
        case .permissionDenied: return 2
        case .noDisplay, .displayNotFound, .windowNotFound: return 3
        case .writeFailed, .recordingFailed: return 1
        }
    }

    public var description: String {
        switch self {
        case .noDisplay: return "no display found"
        case .displayNotFound(let id): return "display not found: \(id)"
        case .windowNotFound(let id): return "window not found: \(id)"
        case .badArgument(let s): return "bad argument: \(s)"
        case .fileExists(let s): return "file already exists: \(s)"
        case .writeFailed(let s): return "write failed: \(s)"
        case .recordingFailed(let s): return "recording failed: \(s)"
        case .permissionDenied(let s): return "permission denied: \(s)"
        }
    }
}
