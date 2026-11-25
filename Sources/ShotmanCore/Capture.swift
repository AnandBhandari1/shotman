import CoreGraphics
import Foundation
import ScreenCaptureKit

public enum Capture {
    public static func listDisplays() async throws -> [DisplayInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        return content.displays.map { display in
            let frame = display.frame
            let mode = CGDisplayCopyDisplayMode(display.displayID)
            let scale = mode.flatMap { $0.width > 0 ? Double($0.pixelWidth) / Double($0.width) : nil } ?? 1
            return DisplayInfo(id: display.displayID, x: frame.minX, y: frame.minY, width: frame.width,
                               height: frame.height, scale: scale, main: display.displayID == mainID)
        }
    }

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

    public static func prepare(_ target: CaptureTarget, showsCursor: Bool = true) async throws -> Prepared {
        let onScreenWindowsOnly: Bool
        if case .window = target { onScreenWindowsOnly = true } else { onScreenWindowsOnly = false }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenWindowsOnly)
        let config = SCStreamConfiguration()
        config.showsCursor = showsCursor
        switch target {
        case .window(let id):
            guard let w = content.windows.first(where: { $0.windowID == id }) else { throw ShotmanError.windowNotFound(id) }
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(filter.contentRect.width * scale)
            config.height = Int(filter.contentRect.height * scale)
            return Prepared(filter: filter, config: config)
        case .fullScreen(let displayID):
            let id = displayID ?? CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                if let displayID { throw ShotmanError.displayNotFound(displayID) }
                throw ShotmanError.noDisplay
            }
            let filter = displayFilter(display, content: content)
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int(CGFloat(display.width) * scale)
            config.height = Int(CGFloat(display.height) * scale)
            return Prepared(filter: filter, config: config)
        case .area(let rect):
            guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite,
                  rect.size.width >= 1, rect.size.height >= 1,
                  let display = content.displays.first(where: { $0.frame.contains(rect) }) else {
                throw ShotmanError.badArgument("area must be inside one display")
            }
            let filter = displayFilter(display, content: content)
            let local = rect.offsetBy(dx: -display.frame.origin.x, dy: -display.frame.origin.y)
            let scale = CGFloat(filter.pointPixelScale)
            config.sourceRect = local
            config.width = Int(local.width * scale)
            config.height = Int(local.height * scale)
            return Prepared(filter: filter, config: config)
        }
    }

    public static func screenshot(_ target: CaptureTarget, showsCursor: Bool = true) async throws -> CGImage {
        let p = try await prepare(target, showsCursor: showsCursor)
        return try await SCScreenshotManager.captureImage(contentFilter: p.filter, configuration: p.config)
    }

    @discardableResult
    public static func screenshot(_ target: CaptureTarget, to url: URL?, showsCursor: Bool = true) async throws -> URL {
        let img = try await screenshot(target, showsCursor: showsCursor)
        return try Output.writePNG(img, to: url)
    }

    private static func displayFilter(_ display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == pid }
        return SCContentFilter(display: display, excludingWindows: ownWindows)
    }
}
