import AppKit
import ImageIO
import ShotmanCore

@MainActor
enum Editor {
    private static var controllers: [EditorWindowController] = []

    static func open(url: URL) {
        guard let image = loadImage(from: url) else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Shotman"
            alert.informativeText = "Could not open image: \(url.lastPathComponent)"
            alert.runModal()
            return
        }

        let controller = EditorWindowController(url: url, image: image) { closed in
            controllers.removeAll { $0 === closed }
        }
        controllers.append(controller)
        NSApp.activate(ignoringOtherApps: true)
        controller.window.makeKeyAndOrderFront(nil)
    }

    private static func loadImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

@MainActor
private final class EditorWindow: NSWindow {
    var onUndo: (() -> Void)?
    var onSave: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "z" {
                onUndo?()
                return true
            }
            if key == "s" {
                onSave?()
                return true
            }
            if key == "w" {
                close()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class EditorWindowController: NSObject, NSWindowDelegate {
    let url: URL
    let window: EditorWindow
    private let canvas: EditorCanvasView
    private let toolControl: NSSegmentedControl
    private let colorWell: NSColorWell
    private let undoButton: NSButton
    private let saveButton: NSButton
    private let copyButton: NSButton
    private let onClose: (EditorWindowController) -> Void
    private var savedResetTask: Task<Void, Never>?
    private var copiedResetTask: Task<Void, Never>?

    init(url: URL, image: CGImage, onClose: @escaping (EditorWindowController) -> Void) {
        self.url = url
        self.onClose = onClose
        self.canvas = EditorCanvasView(image: image)

        let labels = AnnotationTool.allCases.map(\.title)
        self.toolControl = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        self.toolControl.selectedSegment = 0

        self.colorWell = NSColorWell()
        self.colorWell.color = .systemRed

        self.undoButton = NSButton(title: "Undo", target: nil, action: nil)
        self.undoButton.bezelStyle = .rounded
        self.undoButton.isEnabled = false

        self.saveButton = NSButton(title: "Save", target: nil, action: nil)
        self.saveButton.bezelStyle = .rounded

        self.copyButton = NSButton(title: "Copy Image", target: nil, action: nil)
        self.copyButton.bezelStyle = .rounded

        let toolbarHeight: CGFloat = 44
        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
        let maxW = screenFrame.width * 0.82
        let maxH = screenFrame.height * 0.82 - toolbarHeight
        let logicalW = CGFloat(image.width) / backingScale
        let logicalH = CGFloat(image.height) / backingScale
        let fit = min(1.0, min(maxW / max(1, logicalW), maxH / max(1, logicalH)))
        let contentRect = CGRect(
            x: 0,
            y: 0,
            width: max(620, logicalW * fit + 24),
            height: max(360, logicalH * fit + 24 + toolbarHeight)
        )

        self.window = EditorWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        super.init()

        window.title = url.lastPathComponent
        window.minSize = NSSize(width: 620, height: 320)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        toolControl.target = self
        toolControl.action = #selector(toolChanged)
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        undoButton.target = self
        undoButton.action = #selector(undoAction)
        saveButton.target = self
        saveButton.action = #selector(saveAction)
        copyButton.target = self
        copyButton.action = #selector(copyAction)

        canvas.onChange = { [weak self] in
            self?.updateButtons()
        }
        window.onUndo = { [weak self] in
            self?.undoAction()
        }
        window.onSave = { [weak self] in
            self?.saveAction()
        }

        buildLayout(toolbarHeight: toolbarHeight)
    }

    private func buildLayout(toolbarHeight: CGFloat) {
        let root = NSView()
        let toolbar = NSView()
        let separator = NSBox()
        separator.boxType = .separator

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [toolControl, colorWell, spacer, undoButton, copyButton, saveButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        colorWell.translatesAutoresizingMaskIntoConstraints = false
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        separator.translatesAutoresizingMaskIntoConstraints = false
        canvas.translatesAutoresizingMaskIntoConstraints = false

        toolbar.addSubview(stack)
        root.addSubview(toolbar)
        root.addSubview(separator)
        root.addSubview(canvas)

        NSLayoutConstraint.activate([
            colorWell.widthAnchor.constraint(equalToConstant: 36),
            colorWell.heightAnchor.constraint(equalToConstant: 24),

            stack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: toolbar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),

            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: toolbarHeight),

            separator.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            canvas.topAnchor.constraint(equalTo: separator.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        window.contentView = root
    }

    private func updateButtons() {
        undoButton.isEnabled = canvas.canUndo
    }

    @objc private func toolChanged() {
        if let selected = AnnotationTool(rawValue: toolControl.selectedSegment) {
            canvas.tool = selected
        }
    }

    @objc private func colorChanged() {
        canvas.color = colorWell.color
    }

    @objc private func undoAction() {
        canvas.undo()
    }

    @objc private func saveAction() {
        canvas.commitActiveText()
        do {
            guard let image = canvas.renderedImage else { throw ShotmanError.writeFailed("could not draw the edits") }
            try Output.writePNG(image, to: url, overwrite: true)
            Output.copyToClipboard(fileURL: url)
            flashSaved()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Shotman"
            alert.informativeText = String(describing: error)
            alert.runModal()
        }
    }

    @objc private func copyAction() {
        canvas.commitActiveText()
        copiedResetTask?.cancel()
        let copied = canvas.renderedImage.map { Output.copyImage($0) } ?? false
        copyButton.title = copied ? "Copied" : "Copy Failed"
        copiedResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.copyButton.title = "Copy Image"
        }
    }

    private func flashSaved() {
        savedResetTask?.cancel()
        saveButton.title = "Saved"
        savedResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.saveButton.title = "Save"
        }
    }

    func windowWillClose(_ notification: Notification) {
        savedResetTask?.cancel()
        copiedResetTask?.cancel()
        onClose(self)
    }
}
