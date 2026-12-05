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
    private let singleDisplay: Bool
    private let screenFrames: [CGRect]
    private(set) var dragRect: CGRect?
    private(set) var dragScreenFrame: CGRect?
    private(set) var highlight: WindowHit?
    private var windows: [PickerWindow] = []
    private var keyMonitor: Any?
    private var continuation: CheckedContinuation<PickResult?, Never>?
    private var dragStart: CGPoint?
    private var cursorPushed = false
    private var finished = false

    init(mode: Mode, singleDisplay: Bool = false) {
        self.mode = mode
        self.singleDisplay = singleDisplay
        let screens = NSScreen.screens
        screenFrames = screens.map(\.frame)
        windows = screens.map { PickerWindow(screen: $0, session: self) }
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
        for window in windows {
            window.orderFrontRegardless()
            window.makeKey()
        }
        if mode == .window {
            updateHighlight(at: NSEvent.mouseLocation)
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated {
                self?.finish(nil)
            }
            return nil
        }
    }

    func mouseDown(at point: CGPoint, in screenFrame: CGRect) {
        guard mode == .area else { return }
        dragScreenFrame = screenFrame
        let clamped = clamp(point, to: screenFrame)
        dragStart = clamped
        dragRect = CGRect(origin: clamped, size: .zero)
        redraw()
    }

    func drag(to point: CGPoint) {
        if mode == .window {
            updateHighlight(at: point)
            return
        }
        guard let start = dragStart, let screen = dragScreenFrame else { return }
        let frames = singleDisplay ? [screen] : screenFrames
        let target = frames.map { clamp(point, to: $0) }.min {
            hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
        } ?? start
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
        switch mode {
        case .area:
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
        guard mode == .window else { return }
        updateHighlight(at: point)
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
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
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

    private func topLeftPoint(_ point: CGPoint) -> CGPoint {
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

    init(session: OverlaySession, screen: NSScreen) {
        self.session = session
        self.screenFrame = screen.frame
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
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        let selection: CGRect?
        switch session.mode {
        case .area: selection = session.dragRect
        case .window: selection = session.highlight?.frame
        }
        guard let global = selection else { return }
        let local = global.offsetBy(dx: -screenFrame.origin.x, dy: -screenFrame.origin.y)
        let visible = local.intersection(bounds)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return }
        if let context = NSGraphicsContext.current?.cgContext {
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

    private func drawSizeLabel(for visible: CGRect, of drag: CGRect) {
        let text = "\(Int(drag.width)) × \(Int(drag.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = text.size(withAttributes: attributes)
        let padding: CGFloat = 4
        let width = textSize.width + padding * 2
        let height = textSize.height + padding * 2
        var x = visible.minX
        var y = visible.maxY + 2
        if y + height > bounds.maxY {
            y = visible.maxY - height - 2
        }
        x = min(max(x, bounds.minX), bounds.maxX - width)
        let box = CGRect(x: x, y: y, width: width, height: height)
        NSColor.black.withAlphaComponent(0.8).setFill()
        box.fill()
        text.draw(at: CGPoint(x: box.minX + padding, y: box.minY + padding), withAttributes: attributes)
    }
}

@MainActor
final class PickerWindow: NSWindow {
    init(screen: NSScreen, session: OverlaySession) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = .screenSaver
        sharingType = .none
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = OverlayView(session: session, screen: screen)
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeKey: Bool { true }
}
