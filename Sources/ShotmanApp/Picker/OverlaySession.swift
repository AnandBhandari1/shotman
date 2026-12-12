import AppKit
import ShotmanCore

enum PickResult {
    case area(CGRect)
    case window(UInt32)
}

struct WindowHit {
    let id: UInt32
    let frame: CGRect
}

@MainActor
final class OverlaySession {
    enum Mode { case area, window }

    let mode: Mode
    let frozenDisplays: [CGDirectDisplayID: Capture.FrozenDisplay]
    private let singleDisplay: Bool
    private let screenFrames: [CGRect]
    private(set) var dragRect: CGRect?
    private(set) var dragScreenFrame: CGRect?
    private(set) var highlight: WindowHit?
    private(set) var mousePoint: CGPoint = NSEvent.mouseLocation
    private(set) var statusBanner: String?
    private var windows: [PickerWindow] = []
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    private var continuation: CheckedContinuation<PickResult?, Never>?
    private var dragStart: CGPoint?
    private var isPanning = false
    private var panLastPoint: CGPoint?
    private var shiftHeld = false
    private var bannerTask: Task<Void, Never>?
    private var cursorPushed = false
    private var finished = false

    init(mode: Mode, singleDisplay: Bool = false, frozenDisplays: [CGDirectDisplayID: Capture.FrozenDisplay] = [:]) {
        self.mode = mode
        self.singleDisplay = singleDisplay
        self.frozenDisplays = frozenDisplays
        let screens = NSScreen.screens
        screenFrames = screens.map(\.frame)
        windows = screens.map { screen in
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let frozen = displayID.flatMap { frozenDisplays[$0] }
            return PickerWindow(screen: screen, session: self, frozen: frozen)
        }
    }

    func run(_ continuation: CheckedContinuation<PickResult?, Never>) {
        self.continuation = continuation
        if windows.isEmpty {
            finish(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.crosshair.push()
        cursorPushed = true
        mousePoint = NSEvent.mouseLocation
        for window in windows {
            window.orderFrontRegardless()
            window.makeKey()
        }
        if mode == .window {
            updateHighlight(at: mousePoint)
        } else {
            redraw()
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let consume = MainActor.assumeIsolated {
                self?.handleKey(event) ?? false
            }
            return consume ? nil : event
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let shift = event.modifierFlags.contains(.shift)
            MainActor.assumeIsolated {
                self?.handleShiftFlag(shift)
            }
            return event
        }
    }

    private func handleShiftFlag(_ nextShift: Bool) {
        if nextShift != shiftHeld {
            shiftHeld = nextShift
            if mode == .area, dragStart != nil, !isPanning {
                drag(to: mousePoint)
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            if event.keyCode == 49 { // Space released
                isPanning = false
                panLastPoint = nil
                return true
            }
            return false
        }
        switch event.keyCode {
        case 53: // Esc
            finish(nil)
            return true
        case 49: // Space held while dragging pans the selection
            if mode == .area, dragRect != nil, !isPanning {
                isPanning = true
                panLastPoint = mousePoint
            }
            return true
        case 48: // Tab copies hex color under cursor when frozen image is available
            if mode == .area, let hex = hexColor(at: mousePoint) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hex, forType: .string)
                flashStatus("Copied \(hex)")
            }
            return true
        case 123, 124, 125, 126: // Arrow keys nudge cursor by 1pt (10pt with Shift)
            guard mode == .area else { return true }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var dx: CGFloat = 0
            var dy: CGFloat = 0
            if event.keyCode == 123 { dx = -step }
            if event.keyCode == 124 { dx = step }
            if event.keyCode == 125 { dy = -step }
            if event.keyCode == 126 { dy = step }
            let next = CGPoint(x: mousePoint.x + dx, y: mousePoint.y + dy)
            CGWarpMouseCursorPosition(topLeftPoint(next))
            mousePoint = next
            if dragStart != nil {
                drag(to: next)
            } else {
                redraw()
            }
            return true
        default:
            return false
        }
    }

    private func flashStatus(_ text: String) {
        bannerTask?.cancel()
        statusBanner = text
        redraw()
        bannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
            self?.redraw()
        }
    }

    func mouseDown(at point: CGPoint, in screenFrame: CGRect) {
        mousePoint = point
        guard mode == .area else { return }
        dragScreenFrame = screenFrame
        let clamped = clamp(point, to: screenFrame)
        dragStart = clamped
        dragRect = CGRect(origin: clamped, size: .zero)
        redraw()
    }

    func drag(to point: CGPoint) {
        mousePoint = point
        if mode == .window {
            updateHighlight(at: point)
            return
        }
        guard let start = dragStart, let screen = dragScreenFrame else { return }
        let frames = singleDisplay ? [screen] : screenFrames

        if isPanning, let current = dragRect, let last = panLastPoint {
            let dx = point.x - last.x
            let dy = point.y - last.y
            let shifted = current.offsetBy(dx: dx, dy: dy)
            if Capture.isArea(shifted, coveredBy: frames) {
                dragRect = shifted
                dragStart = CGPoint(x: start.x + dx, y: start.y + dy)
            }
            panLastPoint = point
            redraw()
            return
        }

        var target = frames.map { clamp(point, to: $0) }.min {
            hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
        } ?? start

        if shiftHeld {
            let dx = target.x - start.x
            let dy = target.y - start.y
            let side = max(abs(dx), abs(dy))
            target = CGPoint(
                x: start.x + (dx >= 0 ? side : -side),
                y: start.y + (dy >= 0 ? side : -side)
            )
        }

        dragRect = coveredDragRect(from: start, to: target, on: frames)
        redraw()
    }

    private func coveredDragRect(from start: CGPoint, to target: CGPoint, on frames: [CGRect]) -> CGRect {
        func rectangle(toX x: CGFloat, y: CGFloat) -> CGRect {
            CGRect(x: min(start.x, x), y: min(start.y, y), width: abs(x - start.x), height: abs(y - start.y))
        }
        let requested = rectangle(toX: target.x, y: target.y)
        if requested.isEmpty || Capture.isArea(requested, coveredBy: frames) { return requested }

        let xEdges = frames.flatMap { [$0.minX, $0.maxX] }.filter { $0 > requested.minX && $0 < requested.maxX }
        let yEdges = frames.flatMap { [$0.minY, $0.maxY] }.filter { $0 > requested.minY && $0 < requested.maxY }
        let xs = [target.x] + Set(xEdges).sorted()
        let ys = [target.y] + Set(yEdges).sorted()
        var closest = CGRect(origin: start, size: .zero)
        var distance = CGFloat.infinity
        for x in xs {
            for y in ys {
                let offset = hypot(x - target.x, y - target.y)
                let candidate = rectangle(toX: x, y: y)
                if offset < distance, candidate.width >= 1, candidate.height >= 1,
                   Capture.isArea(candidate, coveredBy: frames) {
                    closest = candidate
                    distance = offset
                }
            }
        }
        return closest
    }

    func mouseUp(at point: CGPoint) {
        mousePoint = point
        switch mode {
        case .area:
            isPanning = false
            panLastPoint = nil
            drag(to: point)
            guard let rect = dragRect, rect.width >= 1, rect.height >= 1 else {
                finish(nil)
                return
            }
            let area = topLeftRect(rect)
            let currentFrames = NSScreen.screens.map { topLeftRect($0.frame) }
            finish(Capture.isArea(area, coveredBy: currentFrames) ? .area(area) : nil)
        case .window:
            if let hit = windowUnder(point) {
                finish(.window(hit.id))
            } else {
                finish(nil)
            }
        }
    }

    func moved(to point: CGPoint) {
        mousePoint = point
        if mode == .window {
            updateHighlight(at: point)
        } else {
            redraw()
        }
    }

    func hexColor(at appKitPoint: CGPoint) -> String? {
        guard let pixel = samplePixel(at: appKitPoint) else { return nil }
        return String(format: "#%02X%02X%02X", pixel.r, pixel.g, pixel.b)
    }

    func samplePixel(at appKitPoint: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8)? {
        let topLeft = topLeftPoint(appKitPoint)
        guard let snap = frozenDisplays.values.first(where: { $0.frame.contains(topLeft) }) else { return nil }
        let sx = CGFloat(snap.image.width) / snap.frame.width
        let sy = CGFloat(snap.image.height) / snap.frame.height
        let px = min(max(0, Int(((topLeft.x - snap.frame.minX) * sx).rounded(.down))), snap.image.width - 1)
        let py = min(max(0, Int(((topLeft.y - snap.frame.minY) * sy).rounded(.down))), snap.image.height - 1)
        guard let one = snap.image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (rgba[0], rgba[1], rgba[2])
    }

    private func updateHighlight(at point: CGPoint) {
        highlight = windowUnder(point)
        redraw()
    }

    private func redraw() {
        for window in windows {
            window.contentView?.needsDisplay = true
        }
    }

    var sizeLabelScreen: CGRect? {
        guard let rect = dragRect else { return nil }
        if let start = dragScreenFrame, !rect.intersection(start).isEmpty { return start }
        return screenFrames.first { !rect.intersection($0).isEmpty }
    }

    func finish(_ result: PickResult?) {
        guard !finished else { return }
        finished = true
        bannerTask?.cancel()
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
        continuation?.resume(returning: result)
        continuation = nil
    }

    private var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    private func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX), rect.maxX),
                y: min(max(point.y, rect.minY), rect.maxY))
    }

    func topLeftPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryScreenHeight - point.y)
    }

    private func topLeftRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private func appKitRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private func windowUnder(_ appKitPoint: CGPoint) -> WindowHit? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let point = topLeftPoint(appKitPoint)
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let owner = info[kCGWindowOwnerPID as String] as? Int32, owner != pid else { continue }
            guard let number = info[kCGWindowNumber as String] as? UInt32 else { continue }
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { continue }
            if frame.width >= 1, frame.height >= 1, frame.contains(point) {
                return WindowHit(id: number, frame: appKitRect(frame))
            }
        }
        return nil
    }
}

@MainActor
final class OverlayView: NSView {
    private let session: OverlaySession
    private let screenFrame: CGRect
    private let frozen: Capture.FrozenDisplay?

    init(session: OverlaySession, screen: NSScreen, frozen: Capture.FrozenDisplay?) {
        self.session = session
        self.screenFrame = screen.frame
        self.frozen = frozen
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways], owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        session.mouseDown(at: globalPoint(event), in: screenFrame)
    }

    override func mouseDragged(with event: NSEvent) {
        session.drag(to: globalPoint(event))
    }

    override func mouseUp(with event: NSEvent) {
        session.mouseUp(at: globalPoint(event))
    }

    override func mouseMoved(with event: NSEvent) {
        session.moved(to: globalPoint(event))
    }

    private func globalPoint(_ event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: local.x + screenFrame.origin.x, y: local.y + screenFrame.origin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        if let frozen {
            context.draw(frozen.image, in: bounds)
        }

        NSColor.black.withAlphaComponent(0.32).setFill()
        bounds.fill()

        let selection: CGRect?
        switch session.mode {
        case .area: selection = session.dragRect
        case .window: selection = session.highlight?.frame
        }

        if let global = selection {
            let local = global.offsetBy(dx: -screenFrame.origin.x, dy: -screenFrame.origin.y)
            let visible = local.intersection(bounds)
            if !visible.isNull, visible.width > 0, visible.height > 0 {
                if let frozen {
                    context.saveGState()
                    context.clip(to: visible)
                    context.draw(frozen.image, in: bounds)
                    context.restoreGState()
                } else {
                    context.saveGState()
                    context.setBlendMode(.clear)
                    NSColor.white.setFill()
                    visible.fill()
                    context.restoreGState()
                }
                NSColor.white.setStroke()
                let outline = session.mode == .area ? local : visible
                NSBezierPath(rect: outline.insetBy(dx: 0.5, dy: 0.5)).stroke()
                if session.mode == .area, let drag = session.dragRect, session.sizeLabelScreen == screenFrame {
                    drawSizeLabel(for: visible, of: drag)
                }
            }
        }

        if session.mode == .area, screenFrame.contains(session.mousePoint) {
            drawLoupe(in: context)
        }
    }

    private func drawLoupe(in context: CGContext) {
        guard let frozen else { return }
        let localMouse = CGPoint(x: session.mousePoint.x - screenFrame.origin.x,
                                 y: session.mousePoint.y - screenFrame.origin.y)
        let loupeSize: CGFloat = 104
        let footerHeight: CGFloat = 24
        let totalHeight = loupeSize + footerHeight
        let offset: CGFloat = 22

        var lx = localMouse.x + offset
        var ly = localMouse.y - totalHeight - offset
        if lx + loupeSize > bounds.maxX - 8 { lx = localMouse.x - loupeSize - offset }
        if ly < bounds.minY + 8 { ly = localMouse.y + offset }
        lx = min(max(lx, bounds.minX + 8), bounds.maxX - loupeSize - 8)
        ly = min(max(ly, bounds.minY + 8), bounds.maxY - totalHeight - 8)

        let cardRect = CGRect(x: lx, y: ly, width: loupeSize, height: totalHeight)
        let zoomRect = CGRect(x: lx, y: ly + footerHeight, width: loupeSize, height: loupeSize)
        let footerRect = CGRect(x: lx, y: ly, width: loupeSize, height: footerHeight)

        let path = NSBezierPath(roundedRect: cardRect, xRadius: 10, yRadius: 10)
        context.saveGState()
        path.addClip()

        // Crop a 15x15 point patch around the cursor from the frozen display image
        let patchPts: CGFloat = 15
        let sx = CGFloat(frozen.image.width) / frozen.frame.width
        let sy = CGFloat(frozen.image.height) / frozen.frame.height
        let topLeft = session.topLeftPoint(session.mousePoint)
        let centerPxX = (topLeft.x - frozen.frame.minX) * sx
        let centerPxY = (topLeft.y - frozen.frame.minY) * sy
        let patchW = max(1, (patchPts * sx).rounded())
        let patchH = max(1, (patchPts * sy).rounded())
        let cropRect = CGRect(
            x: max(0, min(CGFloat(frozen.image.width) - patchW, (centerPxX - patchW / 2).rounded())),
            y: max(0, min(CGFloat(frozen.image.height) - patchH, (centerPxY - patchH / 2).rounded())),
            width: min(patchW, CGFloat(frozen.image.width)),
            height: min(patchH, CGFloat(frozen.image.height))
        )

        NSColor.black.setFill()
        zoomRect.fill()
        if let patch = frozen.image.cropping(to: cropRect) {
            context.interpolationQuality = .none
            context.draw(patch, in: zoomRect)
        }

        // Crosshair inside loupe
        let cx = zoomRect.midX
        let cy = zoomRect.midY
        NSColor.white.withAlphaComponent(0.85).setStroke()
        let cross = NSBezierPath()
        cross.lineWidth = 1
        cross.move(to: CGPoint(x: zoomRect.minX, y: cy))
        cross.line(to: CGPoint(x: zoomRect.maxX, y: cy))
        cross.move(to: CGPoint(x: cx, y: zoomRect.minY))
        cross.line(to: CGPoint(x: cx, y: zoomRect.maxY))
        cross.stroke()

        let centerBox = CGRect(x: cx - 3, y: cy - 3, width: 6, height: 6)
        NSColor.systemRed.setStroke()
        NSBezierPath(rect: centerBox).stroke()

        // Footer with hex color (or copied status)
        NSColor(white: 0.10, alpha: 0.92).setFill()
        footerRect.fill()

        let label: String
        if let status = session.statusBanner {
            label = status
        } else if let hex = session.hexColor(at: session.mousePoint) {
            label = "\(hex) ⇥"
        } else {
            label = "\(Int(localMouse.x)), \(Int(localMouse.y))"
        }

        var textX = footerRect.minX + 8
        if session.statusBanner == nil, let rgb = session.samplePixel(at: session.mousePoint) {
            let swatch = CGRect(x: footerRect.minX + 7, y: footerRect.midY - 5, width: 10, height: 10)
            NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1).setFill()
            NSBezierPath(roundedRect: swatch, xRadius: 2, yRadius: 2).fill()
            NSColor.white.withAlphaComponent(0.4).setStroke()
            NSBezierPath(roundedRect: swatch, xRadius: 2, yRadius: 2).stroke()
            textX = swatch.maxX + 5
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let str = label as NSString
        let strSize = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: textX, y: footerRect.midY - strSize.height / 2), withAttributes: attrs)

        context.restoreGState()

        NSColor.white.withAlphaComponent(0.75).setStroke()
        path.lineWidth = 1.25
        path.stroke()
    }

    private func drawSizeLabel(for visible: CGRect, of drag: CGRect) {
        let text = "\(Int(drag.width)) × \(Int(drag.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = text.size(withAttributes: attributes)
        let padding: CGFloat = 5
        let width = textSize.width + padding * 2
        let height = textSize.height + padding * 2
        var x = visible.minX
        var y = visible.maxY + 4
        if y + height > bounds.maxY {
            y = visible.maxY - height - 4
        }
        x = min(max(x, bounds.minX), bounds.maxX - width)
        let box = CGRect(x: x, y: y, width: width, height: height)
        NSColor.black.withAlphaComponent(0.84).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: box.minX + padding, y: box.minY + padding), withAttributes: attributes)
    }
}

@MainActor
final class PickerWindow: NSWindow {
    init(screen: NSScreen, session: OverlaySession, frozen: Capture.FrozenDisplay? = nil) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = .screenSaver
        sharingType = .none
        isOpaque = frozen != nil
        backgroundColor = frozen != nil ? .black : .clear
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = OverlayView(session: session, screen: screen, frozen: frozen)
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeKey: Bool { true }
}
