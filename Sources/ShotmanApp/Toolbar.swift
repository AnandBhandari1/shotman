import AppKit

/// Compact always-on capture bar anchored at the bottom-right corner of the screen.
/// Left group = Screenshots (white icons + 2-char tags); Right group = Recordings (matching icons + red dot badge in a subtle red pill).
/// While recording, the Record group swaps into a live red Stop timer button.
@MainActor
final class CaptureToolbar {
    struct Entry {
        let code: String
        let title: String
        let symbol: String
        let action: HotKeyAction
        let isRecordingAction: Bool
    }

    private static let shotEntries: [Entry] = [
        .init(code: "Fu", title: "Screenshot Full Screen", symbol: "display", action: .shotFull, isRecordingAction: false),
        .init(code: "Wi", title: "Screenshot Window", symbol: "macwindow", action: .shotWindow, isRecordingAction: false),
        .init(code: "Ar", title: "Screenshot Area", symbol: "rectangle.dashed", action: .shotArea, isRecordingAction: false),
        .init(code: "La", title: "Capture Last Area", symbol: "arrow.counterclockwise", action: .shotLastArea, isRecordingAction: false),
    ]

    private static let recordEntries: [Entry] = [
        .init(code: "Fu", title: "Record Full Screen", symbol: "display", action: .recordFull, isRecordingAction: true),
        .init(code: "Wi", title: "Record Window", symbol: "macwindow", action: .recordWindow, isRecordingAction: true),
        .init(code: "Ar", title: "Record Area", symbol: "rectangle.dashed", action: .recordArea, isRecordingAction: true),
        .init(code: "La", title: "Record Last Area", symbol: "arrow.counterclockwise", action: .recordLastArea, isRecordingAction: true),
    ]

    private var panel: NSPanel?
    private var rootRow: NSStackView?
    private var recordPill: NSView?
    private var stopButton: StopPillButton?
    private var lastShotButton: ToolbarButton?
    private var buttons: [HotKeyAction: ToolbarButton] = [:]
    private var entryTitles: [HotKeyAction: String] = [:]
    private var recordingActive = false

    private let perform: (HotKeyAction) -> Void
    private let isEnabled: (HotKeyAction) -> Bool
    private let shortcutLabel: (HotKeyAction) -> String?
    private let openLastShot: () -> Void
    private let hasLastShot: () -> Bool
    private let openFolder: () -> Void

    init(
        perform: @escaping (HotKeyAction) -> Void,
        isEnabled: @escaping (HotKeyAction) -> Bool,
        shortcutLabel: @escaping (HotKeyAction) -> String? = { _ in nil },
        openLastShot: @escaping () -> Void = {},
        hasLastShot: @escaping () -> Bool = { true },
        openFolder: @escaping () -> Void = {}
    ) {
        self.perform = perform
        self.isEnabled = isEnabled
        self.shortcutLabel = shortcutLabel
        self.openLastShot = openLastShot
        self.hasLastShot = hasLastShot
        self.openFolder = openFolder
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() { isVisible ? hide() : show() }

    func hide() { panel?.orderOut(nil) }

    func refresh() {
        for (action, button) in buttons {
            button.isEnabled = isEnabled(action)
            button.updateVisualState()
            if let base = entryTitles[action] {
                if let key = shortcutLabel(action), !key.isEmpty {
                    button.toolTip = "\(base) (\(key))"
                } else {
                    button.toolTip = base
                }
            }
        }
        if let stopButton {
            stopButton.isEnabled = isEnabled(.stopRecording)
            if let key = shortcutLabel(.stopRecording), !key.isEmpty {
                stopButton.toolTip = "Stop Recording (\(key))"
            } else {
                stopButton.toolTip = "Stop Recording"
            }
        }
        if let lastShotButton {
            lastShotButton.isEnabled = hasLastShot()
            lastShotButton.updateVisualState()
        }
    }

    func setRecording(active: Bool, elapsed: String? = nil) {
        let changed = recordingActive != active
        recordingActive = active
        if let elapsed {
            stopButton?.setElapsed(elapsed)
        } else if !active {
            stopButton?.setElapsed("00:00")
        }
        if changed {
            recordPill?.isHidden = active
            stopButton?.isHidden = !active
            resizeKeepingRightEdge()
        }
        refresh()
    }

    func show() {
        let panel = panel ?? build()
        self.panel = panel
        recordPill?.isHidden = recordingActive
        stopButton?.isHidden = !recordingActive
        refresh()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let screen {
            let size = rootRow?.fittingSize ?? panel.frame.size
            panel.setContentSize(size)
            panel.setFrameOrigin(Self.origin(for: size, on: screen))
        }
        panel.orderFrontRegardless()
    }

    private func resizeKeepingRightEdge() {
        guard let panel, let row = rootRow else { return }
        row.layoutSubtreeIfNeeded()
        let newSize = row.fittingSize
        let oldFrame = panel.frame
        let newOrigin = NSPoint(x: oldFrame.maxX - newSize.width, y: oldFrame.minY)
        panel.setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
    }

    /// Bottom-right corner of the screen, beside the Dock.
    private static func origin(for size: NSSize, on screen: NSScreen) -> NSPoint {
        let frame = screen.frame
        return NSPoint(x: frame.maxX - size.width - 16, y: frame.minY + 8)
    }

    private func build() -> NSPanel {
        buttons = [:]
        entryTitles = [:]

        let shotStack = NSStackView(views: Self.shotEntries.map(makeButton))
        shotStack.spacing = 2
        shotStack.alignment = .centerY

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 24),
        ])

        let recStack = NSStackView(views: Self.recordEntries.map(makeButton))
        recStack.spacing = 2
        recStack.alignment = .centerY
        recStack.edgeInsets = NSEdgeInsets(top: 1, left: 3, bottom: 1, right: 3)
        recStack.translatesAutoresizingMaskIntoConstraints = false

        let recPill = NSView()
        recPill.wantsLayer = true
        recPill.layer?.cornerRadius = 8
        recPill.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.14).cgColor
        recPill.layer?.borderWidth = 0.75
        recPill.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.32).cgColor
        recPill.addSubview(recStack)
        NSLayoutConstraint.activate([
            recStack.leadingAnchor.constraint(equalTo: recPill.leadingAnchor),
            recStack.trailingAnchor.constraint(equalTo: recPill.trailingAnchor),
            recStack.topAnchor.constraint(equalTo: recPill.topAnchor),
            recStack.bottomAnchor.constraint(equalTo: recPill.bottomAnchor),
        ])
        self.recordPill = recPill

        let stop = StopPillButton { [weak self] in
            self?.perform(.stopRecording)
        }
        stop.isHidden = !recordingActive
        self.stopButton = stop

        let divider2 = Self.makeDivider()

        let lastBtn = ToolbarButton(
            code: "Ls",
            icon: Self.makeIcon(symbol: "photo", recordBadge: false, description: "Open Last Screenshot"),
            isRecording: false
        ) { [weak self] in
            self?.openLastShot()
        }
        lastBtn.toolTip = "Open Last Screenshot"
        self.lastShotButton = lastBtn

        let folderBtn = ToolbarButton(
            code: "Fd",
            icon: Self.makeIcon(symbol: "folder", recordBadge: false, description: "Open Captures Folder"),
            isRecording: false
        ) { [weak self] in
            self?.openFolder()
        }
        folderBtn.toolTip = "Open Captures Folder"

        let utilStack = NSStackView(views: [lastBtn, folderBtn])
        utilStack.spacing = 2
        utilStack.alignment = .centerY

        let row = NSStackView(views: [shotStack, divider, recPill, stop, divider2, utilStack])
        row.spacing = 6
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        row.translatesAutoresizingMaskIntoConstraints = false
        self.rootRow = row

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 11
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 0.75
        background.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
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

    private static func makeDivider() -> NSView {
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 24),
        ])
        return divider
    }

    private func makeButton(_ entry: Entry) -> NSView {
        let icon = Self.makeIcon(symbol: entry.symbol, recordBadge: entry.isRecordingAction, description: entry.title)
        let button = ToolbarButton(
            code: entry.code,
            icon: icon,
            isRecording: entry.isRecordingAction
        ) { [weak self] in
            self?.perform(entry.action)
        }
        button.toolTip = entry.title
        buttons[entry.action] = button
        entryTitles[entry.action] = entry.title
        return button
    }

    /// Renders a crisp SF Symbol; for recording actions, overlays a small solid red record dot badge on the top-right.
    private static func makeIcon(symbol: String, recordBadge: Bool, description: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(config) else { return nil }
        guard recordBadge else {
            let tinted = base.copy() as? NSImage ?? base
            tinted.isTemplate = true
            return tinted
        }
        let canvas = NSSize(width: 19, height: 15)
        let composed = NSImage(size: canvas, flipped: false) { rect in
            let symSize = base.size
            let drawRect = NSRect(
                x: (rect.width - symSize.width) / 2 - 1,
                y: (rect.height - symSize.height) / 2,
                width: symSize.width,
                height: symSize.height
            )
            if let tint = base.copy() as? NSImage {
                tint.isTemplate = false
                NSColor(srgbRed: 1.0, green: 0.72, blue: 0.70, alpha: 1.0).set()
                tint.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                // Tint via sourceAtop so the symbol is warm light red
                NSGraphicsContext.current?.compositingOperation = .sourceAtop
                NSColor(srgbRed: 1.0, green: 0.78, blue: 0.76, alpha: 1.0).setFill()
                drawRect.fill()
            }
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            let dot = NSRect(x: rect.maxX - 5.5, y: rect.maxY - 5.5, width: 5, height: 5)
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        composed.isTemplate = false
        return composed
    }
}

@MainActor
private final class ToolbarButton: NSButton {
    private let isRecording: Bool
    private let handler: () -> Void
    private var hovered = false

    init(code: String, icon: NSImage?, isRecording: Bool, handler: @escaping () -> Void) {
        self.isRecording = isRecording
        self.handler = handler
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 6
        isBordered = false
        bezelStyle = .regularSquare
        image = icon
        imagePosition = .imageAbove
        alignment = .center
        target = self
        action = #selector(fire)

        let labelColor: NSColor = isRecording
            ? NSColor(srgbRed: 1.0, green: 0.56, blue: 0.52, alpha: 0.95)
            : NSColor.white.withAlphaComponent(0.78)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        attributedTitle = NSAttributedString(
            string: code,
            attributes: [
                .font: NSFont.systemFont(ofSize: 8.5, weight: .semibold),
                .foregroundColor: labelColor,
                .paragraphStyle: style,
            ]
        )
        if !isRecording {
            contentTintColor = .white
        }

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 30),
            heightAnchor.constraint(equalToConstant: 32),
        ])

        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
        updateVisualState()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func fire() {
        guard isEnabled else { return }
        handler()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateVisualState()
    }

    func updateVisualState() {
        alphaValue = isEnabled ? 1.0 : 0.34
        if hovered && isEnabled {
            layer?.backgroundColor = (isRecording
                ? NSColor.systemRed.withAlphaComponent(0.28)
                : NSColor.white.withAlphaComponent(0.16)).cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

@MainActor
private final class StopPillButton: NSButton {
    private let handler: () -> Void
    private var hovered = false

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        isBordered = false
        bezelStyle = .regularSquare
        target = self
        action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 74).isActive = true
        setElapsed("00:00")
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
        updateBackground()
    }

    required init?(coder: NSCoder) { nil }

    func setElapsed(_ text: String) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        attributedTitle = NSAttributedString(
            string: "■ \(text)",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: style,
            ]
        )
    }

    @objc private func fire() {
        guard isEnabled else { return }
        handler()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateBackground()
    }

    private func updateBackground() {
        layer?.backgroundColor = (hovered
            ? NSColor.systemRed.withAlphaComponent(0.95)
            : NSColor.systemRed.withAlphaComponent(0.82)).cgColor
    }
}
