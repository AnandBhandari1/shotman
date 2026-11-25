import CoreGraphics
import Foundation
import ScreenCaptureKit

public enum Capture {
    public static func listWindows() async throws -> [WindowInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows
            .filter { $0.windowLayer == 0 && $0.frame.width > 1 && $0.frame.height > 1 }
            .map {
                WindowInfo(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "", title: $0.title ?? "",
                           x: $0.frame.origin.x, y: $0.frame.origin.y, width: $0.frame.width, height: $0.frame.height)
            }
    }

    public struct Prepared: @unchecked Sendable {
        public let filter: SCContentFilter
        public let config: SCStreamConfiguration
    }

    public static func prepare(_ target: CaptureTarget) async throws -> Prepared {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let config = SCStreamConfiguration()
        config.showsCursor = true
        switch target {
        case .window(let id):
            guard let w = content.windows.first(where: { $0.windowID == id }) else { throw ShotmanError.windowNotFound(id) }
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(filter.contentRect.width * scale)
            config.height = Int(filter.contentRect.height * scale)
            return Prepared(filter: filter, config: config)
        case .fullScreen(let displayID):
            let display = try pickDisplay(content, id: displayID ?? CGMainDisplayID())
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(CGFloat(display.width) * scale)
            config.height = Int(CGFloat(display.height) * scale)
            return Prepared(filter: filter, config: config)
        case .area(let rect):
            guard rect.width >= 1, rect.height >= 1 else { throw ShotmanError.badArgument("area must be at least 1x1") }
            let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) ?? content.displays.first
            guard let display else { throw ShotmanError.noDisplay }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let local = rect.offsetBy(dx: -display.frame.origin.x, dy: -display.frame.origin.y)
                .intersection(CGRect(origin: .zero, size: display.frame.size))
            guard !local.isNull, local.width >= 1 else { throw ShotmanError.badArgument("area is outside the display") }
            let scale = CGFloat(filter.pointPixelScale)
            config.sourceRect = local
            config.width = Int(local.width * scale)
            config.height = Int(local.height * scale)
            return Prepared(filter: filter, config: config)
        }
    }

    public static func screenshot(_ target: CaptureTarget) async throws -> CGImage {
        let p = try await prepare(target)
        return try await SCScreenshotManager.captureImage(contentFilter: p.filter, configuration: p.config)
    }

    @discardableResult
    public static func screenshot(_ target: CaptureTarget, to url: URL?) async throws -> URL {
        let img = try await screenshot(target)
        return try Output.writePNG(img, to: url)
    }

    private static func pickDisplay(_ content: SCShareableContent, id: CGDirectDisplayID) throws -> SCDisplay {
        if let d = content.displays.first(where: { $0.displayID == id }) { return d }
        guard let d = content.displays.first else { throw ShotmanError.noDisplay }
        return d
    }
}
