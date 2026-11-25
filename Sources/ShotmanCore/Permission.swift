import Foundation
import CoreGraphics

public enum Permission {
    public static var hasScreenAccess: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    public static func requestScreenAccess() -> Bool { CGRequestScreenCaptureAccess() }

    public static func isScreenDenied(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && e.code == -3801
    }
}
