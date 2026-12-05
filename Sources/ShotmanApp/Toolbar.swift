import AppKit

/// Floating capture bar at the bottom centre of the screen, like the macOS Cmd+Shift+5 bar.
@MainActor
final class CaptureToolbar {
    struct Entry {
        let title: String
        let symbol: String
        let action: HotKeyAction?
    }

    private static let entries: [[Entry]] = [
        [.init(title: "Screenshot Full", symbol: "display", action: .shotFull),
         .init(title: "Screenshot Window", symbol: "macwindow", action: .shotWindow),
         .init(title: "Screenshot Area", symbol: "viewfinder.rectangular", action: .shotArea),
         .init(title: "Screenshot Last Area", symbol: "arrow.counterclockwise", action: .shotLastArea)],
        [.init(title: "Record Full", symbol: "video.fill", action: .recordFull),
         .init(title: "Record Window", symbol: "video.square.fill", action: .recordWindow),
         .init(title: "Record Area", symbol: "record.circle.fill", action: .recordArea),
         .init(title: "Record Last", symbol: "gobackward", action: .recordLastArea)],
        [.init(title: "Stop", symbol: "stop.fill", action: .stopRecording)],
    ]

    private var panel: NSPanel?
    private var buttons: [HotKeyAction: NSButton] = [:]
    private let perform: (HotKeyAction) -> Void
    private let isEnabled: (HotKeyAction) -> Bool

    init(perform: @escaping (HotKeyAction) -> Void, isEnabled: @escaping (HotKeyAction) -> Bool) {
        self.perform = perform
        self.isEnabled = isEnabled
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() { isVisible ? hide() : show() }

    func hide() { panel?.orderOut(nil) }

    func refresh() {
        for (action, button) in buttons { button.isEnabled = isEnabled(action) }
    }

    func show() {
        let panel = panel ?? build()
        self.panel = panel
        refresh()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let screen {
            panel.setFrameOrigin(Self.origin(for: panel.frame.size, on: screen))
        }
        panel.orderFrontRegardless()
    }

    /// Bottom-right corner of the screen, beside the Dock.
    private static func origin(for size: NSSize, on screen: NSScreen) -> NSPoint {
        let frame = screen.frame
        return NSPoint(x: frame.maxX - size.width - 16, y: frame.minY + 8)
    }

    private func build() -> NSPanel {
        buttons = [:]
        let groups = Self.entries.map { group -> NSStackView in
            let stack = NSStackView(views: group.map(makeButton))
            stack.spacing = 0
            return stack
        }
        var views: [NSView] = []
        for (index, group) in groups.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                line.heightAnchor.constraint(equalToConstant: 16).isActive = true
                views.append(line)
            }
            views.append(group)
        }
        let row = NSStackView(views: views)
        row.spacing = 4
        row.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 9
        background.layer?.masksToBounds = true
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            row.topAnchor.constraint(equalTo: background.topAnchor),
            row.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        let size = row.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func makeButton(_ entry: Entry) -> NSButton {
        let button = ActionButton.make(entry.title) { [weak self] in
            guard let self else { return }
            guard let action = entry.action else { return }
            self.perform(action)
        }
        button.title = ""
        button.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: entry.title)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        button.imagePosition = .imageOnly
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.toolTip = entry.title
        let recording = [.recordFull, .recordWindow, .recordArea, .recordLastArea, .stopRecording].contains(entry.action)
        button.contentTintColor = recording ? .systemRed : .labelColor
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        if let action = entry.action { buttons[action] = button }
        return button
    }
}
