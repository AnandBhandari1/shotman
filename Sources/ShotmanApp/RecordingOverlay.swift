import AppKit
import ShotmanCore

@MainActor
enum RecordingOverlay {
    private static var windows: [NSWindow] = []
    private static var timer: Timer?
    private static var followTimer: Timer?

    static func show(target: CaptureTarget, onStop: @escaping () -> Void, onTick: @escaping (String) -> Void) {
        hide()
        let frame = appKitFrame(for: target)
        let isFullScreen: Bool
        if case .fullScreen = target { isFullScreen = true } else { isFullScreen = false }
        let borderFrame = isFullScreen ? frame : frame.insetBy(dx: -3, dy: -3)

        let border = NSWindow(contentRect: borderFrame, styleMask: .borderless, backing: .buffered, defer: false)
        border.isOpaque = false
        border.backgroundColor = .clear
        border.ignoresMouseEvents = true
        border.level = .screenSaver
        border.sharingType = .none
        border.collectionBehavior = [.canJoinAllSpaces, .stationary]
        let box = NSView()
        box.wantsLayer = true
        box.layer?.borderColor = NSColor.systemRed.cgColor
        box.layer?.borderWidth = 3
        border.contentView = box
        border.orderFrontRegardless()

        let started = Date()
        let button = ActionButton.make("■ Stop 00:00") { onStop() }
        button.contentTintColor = .systemRed
        let panelSize = NSSize(width: 140, height: 34)
        let origin = panelOrigin(for: target, frame: frame, panelSize: panelSize)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: panelSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        button.frame = NSRect(origin: .zero, size: panelSize)
        panel.contentView = button
        panel.orderFrontRegardless()

        windows = [border, panel]
        onTick("00:00")
        let tick = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let s = Int(Date().timeIntervalSince(started))
                let text = String(format: "%02d:%02d", s / 60, s % 60)
                button.title = "■ Stop \(text)"
                onTick(text)
            }
        }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick

        if case .window(let id) = target {
            let follow = Timer(timeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    guard let next = windowAppKitFrame(id: id) else { return }
                    let nextBorder = next.insetBy(dx: -3, dy: -3)
                    if border.frame != nextBorder {
                        border.setFrame(nextBorder, display: true)
                    }
                }
            }
            RunLoop.main.add(follow, forMode: .common)
            followTimer = follow
        }
    }

    static func hide() {
        timer?.invalidate()
        timer = nil
        followTimer?.invalidate()
        followTimer = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    private static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    private static func appKitRect(_ topLeftRect: CGRect) -> NSRect {
        NSRect(x: topLeftRect.minX, y: primaryScreenHeight - topLeftRect.maxY, width: topLeftRect.width, height: topLeftRect.height)
    }

    private static func screen(for displayID: CGDirectDisplayID?) -> NSScreen? {
        let id = displayID ?? CGMainDisplayID()
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        } ?? NSScreen.screens.first
    }

    private static func windowAppKitFrame(id: CGWindowID) -> NSRect? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
        guard let b = list?.first?[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b) else {
            return nil
        }
        return appKitRect(r)
    }

    private static func appKitFrame(for target: CaptureTarget) -> NSRect {
        switch target {
        case .area(let r):
            return appKitRect(r)
        case .window(let id):
            return windowAppKitFrame(id: id) ?? NSScreen.main?.frame ?? NSScreen.screens.first?.frame ?? .zero
        case .fullScreen(let displayID):
            return screen(for: displayID)?.frame ?? .zero
        }
    }

    private static func panelOrigin(for target: CaptureTarget, frame: NSRect, panelSize: NSSize) -> NSPoint {
        let targetScreen: NSScreen?
        switch target {
        case .fullScreen(let displayID):
            targetScreen = screen(for: displayID)
        case .area, .window:
            targetScreen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main ?? NSScreen.screens.first
        }
        let visible = targetScreen?.visibleFrame ?? frame
        let topRight = NSPoint(
            x: max(visible.minX, visible.maxX - panelSize.width - 12),
            y: max(visible.minY, visible.maxY - panelSize.height - 8)
        )
        if case .fullScreen = target {
            return topRight
        }
        let gap: CGFloat = 8
        let clampedX = max(visible.minX, min(frame.maxX - panelSize.width, visible.maxX - panelSize.width))
        let clampedY = max(visible.minY, min(frame.maxY - panelSize.height, visible.maxY - panelSize.height))
        let candidates = [
            NSRect(x: clampedX, y: frame.minY - panelSize.height - gap, width: panelSize.width, height: panelSize.height),
            NSRect(x: clampedX, y: frame.maxY + gap, width: panelSize.width, height: panelSize.height),
            NSRect(x: frame.maxX + gap, y: clampedY, width: panelSize.width, height: panelSize.height),
            NSRect(x: frame.minX - panelSize.width - gap, y: clampedY, width: panelSize.width, height: panelSize.height),
        ]
        if let placed = candidates.first(where: { visible.contains($0) && !$0.intersects(frame) }) {
            return placed.origin
        }
        return topRight
    }
}
