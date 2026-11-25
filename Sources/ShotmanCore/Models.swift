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

public struct RecordOptions: Sendable {
    public var target: CaptureTarget
    public var fps: Int
    public var mic: Bool
    public var systemAudio: Bool
    public var output: URL?

    public init(target: CaptureTarget, fps: Int = 30, mic: Bool = false, systemAudio: Bool = false, output: URL? = nil) {
        self.target = target
        self.fps = fps
        self.mic = mic
        self.systemAudio = systemAudio
        self.output = output
    }
}

public enum ShotmanError: Error, CustomStringConvertible {
    case noDisplay
    case windowNotFound(UInt32)
    case badArgument(String)
    case writeFailed(String)
    case recordingFailed(String)

    public var description: String {
        switch self {
        case .noDisplay: return "no display found"
        case .windowNotFound(let id): return "window not found: \(id)"
        case .badArgument(let s): return "bad argument: \(s)"
        case .writeFailed(let s): return "write failed: \(s)"
        case .recordingFailed(let s): return "recording failed: \(s)"
        }
    }
}
