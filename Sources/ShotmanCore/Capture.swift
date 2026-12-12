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
                  let display = content.displays.first(where: { isArea(rect, coveredBy: [$0.frame]) }) else {
                throw ShotmanError.badArgument("area must be inside one display")
            }
            let filter = displayFilter(display, content: content)
            let local = rect.intersection(display.frame).offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            return prepareArea(local, filter: filter, showsCursor: showsCursor)
        }
    }

    public static func screenshot(_ target: CaptureTarget, showsCursor: Bool = true) async throws -> CGImage {
        if case .area(let rect) = target {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let displays = content.displays.filter {
                CGDisplayMirrorsDisplay($0.displayID) == kCGNullDirectDisplay && !$0.frame.intersection(rect).isEmpty
            }
            let filters = Dictionary(uniqueKeysWithValues: displays.map { ($0.displayID, displayFilter($0, content: content)) })
            let layout = try AreaLayout(rect: rect, displays: displays.map {
                AreaLayout.Display(id: $0.displayID, frame: $0.frame, scale: CGFloat(filters[$0.displayID]!.pointPixelScale))
            })
            let parts = Dictionary(uniqueKeysWithValues: layout.tiles.map {
                ($0.display.id, prepareArea($0.source, filter: filters[$0.display.id]!, showsCursor: showsCursor,
                                            pixelSize: $0.destination.size))
            })
            return try await layout.capture { tile in
                let part = parts[tile.display.id]!
                return try await SCScreenshotManager.captureImage(contentFilter: part.filter, configuration: part.config)
            }
        }
        let p = try await prepare(target, showsCursor: showsCursor)
        return try await SCScreenshotManager.captureImage(contentFilter: p.filter, configuration: p.config)
    }

    private static func prepareArea(_ source: CGRect, filter: SCContentFilter, showsCursor: Bool,
                                    pixelSize: CGSize? = nil) -> Prepared {
        let config = SCStreamConfiguration()
        config.showsCursor = showsCursor
        config.sourceRect = source
        let scale = CGFloat(filter.pointPixelScale)
        let size = pixelSize ?? CGSize(width: source.width * scale, height: source.height * scale)
        config.width = max(1, Int(size.width.rounded()))
        config.height = max(1, Int(size.height.rounded()))
        config.scalesToFit = true
        config.preservesAspectRatio = false
        return Prepared(filter: filter, config: config)
    }

    public static func isArea(_ rect: CGRect, coveredBy frames: [CGRect]) -> Bool {
        guard !rect.isEmpty, rect.minX < rect.maxX, rect.minY < rect.maxY else { return false }
        let tolerance: CGFloat = 1e-6
        let screens = frames.filter { !$0.intersection(rect).isEmpty }.sorted { $0.minY < $1.minY }
        let interiorEdges = screens.flatMap { [$0.minX, $0.maxX] }.filter { $0 > rect.minX && $0 < rect.maxX }
        let edges = [rect.minX] + Set(interiorEdges).sorted() + [rect.maxX]
        for (left, right) in zip(edges, edges.dropFirst()) {
            var coveredTo = rect.minY
            for screen in screens where screen.minX - left <= tolerance && right - screen.maxX <= tolerance {
                if screen.minY - coveredTo > tolerance { break }
                coveredTo = max(coveredTo, screen.maxY)
            }
            if coveredTo <= rect.minY || rect.maxY - coveredTo > tolerance { return false }
        }
        return true
    }

    public struct FrozenDisplay: @unchecked Sendable {
        public let id: CGDirectDisplayID
        public let frame: CGRect
        public let scale: CGFloat
        public let image: CGImage

        public init(id: CGDirectDisplayID, frame: CGRect, scale: CGFloat, image: CGImage) {
            self.id = id
            self.frame = frame
            self.scale = scale
            self.image = image
        }
    }

    /// Captures all active non-mirrored displays concurrently for freeze-screen area selection and loupe preview.
    public static func captureFrozenDisplays(showsCursor: Bool = false) async -> [CGDirectDisplayID: FrozenDisplay] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else {
            return [:]
        }
        let displays = content.displays.filter { CGDisplayMirrorsDisplay($0.displayID) == kCGNullDirectDisplay }
        return await withTaskGroup(of: FrozenDisplay?.self) { group in
            for display in displays {
                let filter = displayFilter(display, content: content)
                let scale = CGFloat(filter.pointPixelScale)
                let config = SCStreamConfiguration()
                config.showsCursor = showsCursor
                config.width = max(1, Int(CGFloat(display.width) * scale))
                config.height = max(1, Int(CGFloat(display.height) * scale))
                let frame = display.frame
                let id = display.displayID
                group.addTask {
                    guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
                        return nil
                    }
                    return FrozenDisplay(id: id, frame: frame, scale: scale, image: img)
                }
            }
            var result: [CGDirectDisplayID: FrozenDisplay] = [:]
            for await item in group {
                if let item { result[item.id] = item }
            }
            return result
        }
    }

    /// Crops a global top-left `rect` directly from frozen display snapshots without re-capturing.
    public static func crop(_ rect: CGRect, from frozen: [CGDirectDisplayID: FrozenDisplay]) async throws -> CGImage {
        let overlapping = frozen.values.filter { !$0.frame.intersection(rect).isEmpty }
        let layout = try AreaLayout(rect: rect, displays: overlapping.map {
            AreaLayout.Display(id: $0.id, frame: $0.frame, scale: $0.scale)
        })
        return try await layout.capture { tile in
            guard let snap = frozen[tile.display.id] else {
                throw ShotmanError.displayNotFound(tile.display.id)
            }
            let sx = CGFloat(snap.image.width) / snap.frame.width
            let sy = CGFloat(snap.image.height) / snap.frame.height
            let cropRect = CGRect(
                x: max(0, (tile.source.minX * sx).rounded()),
                y: max(0, (tile.source.minY * sy).rounded()),
                width: max(1, (tile.source.width * sx).rounded()),
                height: max(1, (tile.source.height * sy).rounded())
            ).intersection(CGRect(x: 0, y: 0, width: snap.image.width, height: snap.image.height))
            guard !cropRect.isEmpty, let cropped = snap.image.cropping(to: cropRect) else {
                throw ShotmanError.writeFailed("could not crop frozen display image")
            }
            return cropped
        }
    }

    @discardableResult
    public static func screenshot(_ target: CaptureTarget, to url: URL?, showsCursor: Bool = true, overwrite: Bool = false) async throws -> URL {
        let img = try await screenshot(target, showsCursor: showsCursor)
        return try Output.writePNG(img, to: url, overwrite: overwrite)
    }

    private static func displayFilter(_ display: SCDisplay, content: SCShareableContent) -> SCContentFilter {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == pid }
        return SCContentFilter(display: display, excludingWindows: ownWindows)
    }
}

struct AreaLayout {
    struct Display: Sendable {
        let id: CGDirectDisplayID
        let frame: CGRect
        let scale: CGFloat
    }

    struct Tile: Sendable {
        let display: Display
        let source: CGRect
        let destination: CGRect
    }

    let pixelSize: CGSize
    let tiles: [Tile]

    init(rect: CGRect, displays: [Display]) throws {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.width >= 1, rect.size.height >= 1 else {
            throw ShotmanError.badArgument("area must have a finite position and positive dimensions")
        }
        let candidates = displays.first { Capture.isArea(rect, coveredBy: [$0.frame]) }.map { [$0] } ?? displays
        let pieces = candidates.compactMap { display -> (Display, CGRect)? in
            let overlap = rect.intersection(display.frame)
            return overlap.isEmpty ? nil : (display, overlap)
        }
        guard Capture.isArea(rect, coveredBy: candidates.map(\.frame)), let scale = pieces.map({ $0.0.scale }).max() else {
            throw ShotmanError.badArgument("the entire area must be covered by the connected displays")
        }
        let size = CGSize(width: max(1, (rect.width * scale).rounded()), height: max(1, (rect.height * scale).rounded()))
        pixelSize = size
        func pixelX(_ x: CGFloat) -> CGFloat { ((x - rect.minX) * size.width / rect.width).rounded() }
        func pixelY(_ y: CGFloat) -> CGFloat { ((y - rect.minY) * size.height / rect.height).rounded() }
        tiles = pieces.map { display, overlap in
            let left = pixelX(overlap.minX), right = pixelX(overlap.maxX)
            let top = pixelY(overlap.minY), bottom = pixelY(overlap.maxY)
            return Tile(display: display, source: overlap.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY),
                        destination: CGRect(x: left, y: size.height - bottom, width: right - left, height: bottom - top))
        }.filter { !$0.destination.isEmpty }
    }

    func capture(using snapshot: @escaping @Sendable (Tile) async throws -> CGImage) async throws -> CGImage {
        if tiles.count == 1 { return try await snapshot(tiles[0]) }
        let layers = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, tile) in tiles.enumerated() {
                group.addTask { (index, try await snapshot(tile)) }
            }
            var images: [(Int, CGImage)] = []
            for try await layer in group { images.append(layer) }
            return images.sorted { $0.0 < $1.0 }
        }
        let spaces = layers.compactMap { $0.1.colorSpace }.filter {
            $0.model == .rgb && $0.supportsOutput && !CGColorSpaceUsesExtendedRange($0)
        }
        let preferred = spaces.first(where: { $0.isWideGamutRGB }) ?? spaces.first
        func makeContext(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: Int(pixelSize.width), height: Int(pixelSize.height),
                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let context = preferred.flatMap(makeContext)
                ?? CGColorSpace(name: CGColorSpace.displayP3).flatMap(makeContext)
                ?? makeContext(CGColorSpaceCreateDeviceRGB()) else {
            throw ShotmanError.writeFailed("could not allocate area image")
        }
        context.clear(CGRect(origin: .zero, size: pixelSize))
        for (index, image) in layers { context.draw(image, in: tiles[index].destination) }
        guard let image = context.makeImage() else { throw ShotmanError.writeFailed("could not create area image") }
        return image
    }
}
