import CoreGraphics
import Foundation
import ScreenCaptureKit

public enum Permission {
    public static var hasScreenAccess: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    public static func requestScreenAccess() -> Bool { CGRequestScreenCaptureAccess() }

    /// Verifies live ScreenCaptureKit access directly (avoids stale false negatives from CGPreflightScreenCaptureAccess on macOS 15+).
    public static func checkScreenCaptureKit() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            return true
        } catch {
            return false
        }
    }

    public static func isScreenDenied(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && e.code == -3801
    }
}
