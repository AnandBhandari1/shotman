import AppKit
import ImageIO
import ShotmanCore

/// Borderless, always-on-top floating reference window for pinned screenshots.
@MainActor
enum PinnedWindow {
    private static var controllers: [PinnedWindowController] = []

    static func pin(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        pin(image: image, sourceURL: url)
    }

    static func pin(image: CGImage, sourceURL: URL? = nil) {
        let controller = PinnedWindowController(image: image, sourceURL: sourceURL) { closed in
            controllers.removeAll { $0 === closed }
        }
        controllers.append(controller)
        controller.show()
    }
}

@MainActor
private final class PinnedWindowController: NSObject, NSWindowDelegate {
    private let image: CGImage
    private let sourceURL: URL?
    private let window: PinnedPanel
    private let onClose: (PinnedWindowController) -> Void
    private let naturalSize: NSSize
    private var scale: CGFloat = 1.0
    private var dimmed = false

    init(image: CGImage, sourceURL: URL?, onClose: @escaping (PinnedWindowController) -> Void) {
        self.image = image
        self.sourceURL = sourceURL
        self.onClose = onClose

        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let backing = screen?.backingScaleFactor ?? 2.0
        let raw = NSSize(width: max(60, CGFloat(image.width) / backing),
                         height: max(60, CGFloat(image.height) / backing))
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let fit = min(1.0, (visible.width * 0.65) / raw.width, (visible.height * 0.65) / raw.height)
        self.naturalSize = NSSize(width: (raw.width * fit).rounded(), height: (raw.height * fit).rounded())

        let origin = NSPoint(x: visible.midX - naturalSize.width / 2, y: visible.midY - naturalSize.height / 2)
        self.window = PinnedPanel(
            contentRect: NSRect(origin: origin, size: naturalSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.delegate = self
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.hidesOnDeactivate = false
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PinnedContentView(
            image: image,
            onCopy: { [weak self] in self?.copyImage() },
            onEdit: { [weak self] in self?.openInEditor() },
            onToggleOpacity: { [weak self] in self?.toggleOpacity() },
            onClose: { [weak self] in self?.close() },
            onScrollZoom: { [weak self] delta in self?.zoom(by: delta) },
            onResetZoom: { [weak self] in self?.setScale(1.0) }
        )
        window.contentView = view
        window.onKey = { [weak self] event in
            guard let self else { return false }
            if event.keyCode == 53 { self.close(); return true } // Esc
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "w": self.close(); return true
                case "c": self.copyImage(); return true
                case "=", "+": self.setScale(self.scale * 1.15); return true
                case "-": self.setScale(self.scale / 1.15); return true
                case "0": self.setScale(1.0); return true
                default: break
                }
            }
            return false
        }
    }

    func show() {
        window.orderFrontRegardless()
    }

    private func copyImage() {
        _ = Output.copyImage(image)
    }

    private func openInEditor() {
        if let url = sourceURL, FileManager.default.fileExists(atPath: url.path) {
            close()
            Editor.open(url: url)
        } else if let url = try? Output.writePNG(image, to: nil) {
            close()
            Editor.open(url: url)
        }
    }

    private func toggleOpacity() {
        dimmed.toggle()
        window.alphaValue = dimmed ? 0.55 : 1.0
    }

    private func zoom(by delta: CGFloat) {
        let factor = 1.0 + max(-0.2, min(0.2, delta * 0.02))
        setScale(scale * factor)
    }

    private func setScale(_ next: CGFloat) {
        let clamped = max(0.25, min(3.0, next))
        guard abs(clamped - scale) > 0.001 else { return }
        scale = clamped
        let old = window.frame
        let newSize = NSSize(width: (naturalSize.width * scale).rounded(),
                             height: (naturalSize.height * scale).rounded())
        let origin = NSPoint(x: old.midX - newSize.width / 2, y: old.midY - newSize.height / 2)
        window.setFrame(NSRect(origin: origin, size: newSize), display: true)
    }

    private func close() {
        window.orderOut(nil)
        onClose(self)
    }

    func windowWillClose(_ notification: Notification) {
        onClose(self)
    }
}

@MainActor
private final class PinnedPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

@MainActor
private final class PinnedContentView: NSView {
    private let image: CGImage
    private let overlayBar: NSVisualEffectView
    private let onCopy: () -> Void
    private let onEdit: () -> Void
    private let onToggleOpacity: () -> Void
    private let onClose: () -> Void
    private let onScrollZoom: (CGFloat) -> Void
    private let onResetZoom: () -> Void

    init(
        image: CGImage,
        onCopy: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onToggleOpacity: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onScrollZoom: @escaping (CGFloat) -> Void,
        onResetZoom: @escaping () -> Void
    ) {
        self.image = image
        self.onCopy = onCopy
        self.onEdit = onEdit
        self.onToggleOpacity = onToggleOpacity
        self.onClose = onClose
        self.onScrollZoom = onScrollZoom
        self.onResetZoom = onResetZoom
        self.overlayBar = NSVisualEffectView()
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor

        let imageView = NSImageView()
        imageView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        imageView.imageScaling = .scaleAxesIndependently
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        overlayBar.material = .hudWindow
        overlayBar.state = .active
        overlayBar.wantsLayer = true
        overlayBar.layer?.cornerRadius = 7
        overlayBar.layer?.masksToBounds = true
        overlayBar.alphaValue = 0
        overlayBar.translatesAutoresizingMaskIntoConstraints = false

        let buttons = [
            makeOverlayButton("doc.on.doc", "Copy Image", onCopy),
            makeOverlayButton("pencil", "Edit", onEdit),
            makeOverlayButton("circle.lefthalf.filled", "Toggle Opacity", onToggleOpacity),
            makeOverlayButton("xmark", "Close (Esc)", onClose),
        ]
        let stack = NSStackView(views: buttons)
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 4, bottom: 3, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlayBar.addSubview(stack)
        addSubview(overlayBar)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: overlayBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: overlayBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: overlayBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: overlayBar.bottomAnchor),

            overlayBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            overlayBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])

        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(tracking)
    }

    required init?(coder: NSCoder) { nil }

    private func makeOverlayButton(_ symbol: String, _ tip: String, _ action: @escaping () -> Void) -> NSButton {
        let b = ActionButton.make("", action)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        b.imagePosition = .imageOnly
        b.isBordered = false
        b.toolTip = tip
        b.contentTintColor = .white
        b.widthAnchor.constraint(equalToConstant: 22).isActive = true
        b.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return b
    }

    override func mouseEntered(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; overlayBar.animator().alphaValue = 1 }
    }

    override func mouseExited(with event: NSEvent) {
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; overlayBar.animator().alphaValue = 0 }
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollZoom(event.scrollingDeltaY)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onClose()
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("Copy Image", #selector(menuCopy)))
        menu.addItem(makeMenuItem("Open in Editor", #selector(menuEdit)))
        menu.addItem(makeMenuItem("Toggle Opacity", #selector(menuOpacity)))
        menu.addItem(makeMenuItem("Reset Size (⌘0)", #selector(menuReset)))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("Close (Esc)", #selector(menuClose)))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func makeMenuItem(_ title: String, _ sel: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func menuCopy() { onCopy() }
    @objc private func menuEdit() { onEdit() }
    @objc private func menuOpacity() { onToggleOpacity() }
    @objc private func menuReset() { onResetZoom() }
    @objc private func menuClose() { onClose() }
}
