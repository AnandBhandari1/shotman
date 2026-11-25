import AppKit
import ShotmanCore

@MainActor
enum RecordingOverlay {
    private static var windows: [NSWindow] = []
    private static var timer: Timer?

    static func show(target: CaptureTarget, onStop: @escaping () -> Void, onTick: @escaping (String) -> Void) {
        hide()
        let frame = appKitFrame(for: target)
        let border = NSWindow(contentRect: frame.insetBy(dx: -3, dy: -3), styleMask: .borderless, backing: .buffered, defer: false)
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
        let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? frame
        var origin = NSPoint(x: frame.maxX - panelSize.width, y: frame.minY - panelSize.height - 8)
        if origin.y < visible.minY { origin.y = frame.minY + 8 }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - panelSize.width)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: panelSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.sharingType = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        button.frame = NSRect(origin: .zero, size: panelSize)
        panel.contentView = button
        panel.orderFrontRegardless()

        windows = [border, panel]
        onTick("00:00")
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let s = Int(Date().timeIntervalSince(started))
                let text = String(format: "%02d:%02d", s / 60, s % 60)
                button.title = "■ Stop \(text)"
                onTick(text)
            }
        }
    }

    static func hide() {
        timer?.invalidate()
        timer = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    private static func appKitFrame(for target: CaptureTarget) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let flip = { (r: CGRect) in NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height) }
        switch target {
        case .area(let r):
            return flip(r)
        case .window(let id):
            let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]]
            if let b = list?.first?[kCGWindowBounds as String] as? NSDictionary,
               let r = CGRect(dictionaryRepresentation: b) {
                return flip(r)
            }
            return NSScreen.main?.frame ?? .zero
        case .fullScreen(let displayID):
            let id = displayID ?? CGMainDisplayID()
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            } ?? NSScreen.main
            return (screen?.frame ?? .zero).insetBy(dx: 3, dy: 3)
        }
    }
}
