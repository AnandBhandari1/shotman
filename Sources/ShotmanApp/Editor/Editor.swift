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
        open(image: image, url: url, title: url.lastPathComponent)
    }

    static func open(image: CGImage, url: URL? = nil, title: String = "Clipboard") {
        let controller = EditorWindowController(url: url, title: title, image: image) { closed in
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
    var onRedo: (() -> Void)?
    var onSave: (() -> Void)?
    var onCopy: (() -> Void)?
    var onEnter: (() -> Bool)?
    var onEscape: (() -> Bool)?
    var onToolNumber: ((Int) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            onRedo?()
            return true
        }
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            if key == "z" {
                onUndo?()
                return true
            }
            if key == "s" {
                onSave?()
                return true
            }
            if key == "c", !(firstResponder is NSTextView) {
                onCopy?()
                return true
            }
            if key == "w" {
                close()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !(firstResponder is NSTextView) {
            if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                if onEnter?() == true { return }
            }
            if event.keyCode == 53 { // Escape
                if onEscape?() == true { return }
            }
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let chars = event.charactersIgnoringModifiers, let digit = Int(chars),
               (1...AnnotationTool.allCases.count).contains(digit) {
                onToolNumber?(digit - 1)
                return
            }
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class SwatchButton: NSButton {
    let swatchColor: NSColor
    private let handler: () -> Void

    init(name: String, color: NSColor, handler: @escaping () -> Void) {
        self.swatchColor = color
        self.handler = handler
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = name
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = color.cgColor
        target = self
        action = #selector(fire)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 18),
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { nil }

    func setSelected(_ selected: Bool) {
        if selected {
            layer?.borderWidth = 2.5
            layer?.borderColor = NSColor.white.cgColor
        } else {
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        }
    }

    @objc private func fire() { handler() }
}

@MainActor
private final class EditorWindowController: NSObject, NSWindowDelegate {
    private var url: URL?
    let window: EditorWindow
    private let canvas: EditorCanvasView
    private let toolControl: NSSegmentedControl
    private let styleControl: NSSegmentedControl
    private let weightControl: NSSegmentedControl
    private let backdropControl: NSSegmentedControl
    private var swatchButtons: [SwatchButton] = []
    private let colorWell: NSColorWell
    private let undoButton: NSButton
    private let redoButton: NSButton
    private let pinButton: NSButton
    private let copyButton: NSButton
    private let saveButton: NSButton
    private let onClose: (EditorWindowController) -> Void
    private var closeTask: Task<Void, Never>?

    init(url: URL?, title: String, image: CGImage, onClose: @escaping (EditorWindowController) -> Void) {
        self.url = url
        self.onClose = onClose
        self.canvas = EditorCanvasView(image: image)

        let toolLabels = AnnotationTool.allCases.map(\.title)
        self.toolControl = NSSegmentedControl(labels: toolLabels, trackingMode: .selectOne, target: nil, action: nil)
        self.toolControl.selectedSegment = 0
        for (idx, tool) in AnnotationTool.allCases.enumerated() {
            if let img = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium)) {
                self.toolControl.setImage(img, forSegment: idx)
            }
            self.toolControl.setToolTip("\(tool.title) (\(idx + 1))", forSegment: idx)
        }

        self.styleControl = NSSegmentedControl(labels: AnnotationStyle.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        self.styleControl.selectedSegment = 0
        self.styleControl.setToolTip("Crisp rounded vector style", forSegment: 0)
        self.styleControl.setToolTip("Excalidraw hand-drawn sketch style", forSegment: 1)

        self.weightControl = NSSegmentedControl(labels: StrokeWeight.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        self.weightControl.selectedSegment = StrokeWeight.medium.rawValue

        self.backdropControl = NSSegmentedControl(labels: BackdropPreset.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        self.backdropControl.selectedSegment = 0

        self.colorWell = NSColorWell()
        self.colorWell.color = EditorRenderer.swatchColors[0].color
        self.colorWell.toolTip = "Custom Color"

        self.undoButton = NSButton(title: "Undo", target: nil, action: nil)
        self.undoButton.bezelStyle = .rounded
        self.undoButton.isEnabled = false
        self.undoButton.toolTip = "Undo (⌘Z)"

        self.redoButton = NSButton(title: "Redo", target: nil, action: nil)
        self.redoButton.bezelStyle = .rounded
        self.redoButton.isEnabled = false
        self.redoButton.toolTip = "Redo (⌘⇧Z)"

        self.pinButton = NSButton(title: "Pin", target: nil, action: nil)
        self.pinButton.bezelStyle = .rounded
        self.pinButton.toolTip = "Pin floating on screen"

        self.copyButton = NSButton(title: "Copy", target: nil, action: nil)
        self.copyButton.bezelStyle = .rounded
        self.copyButton.toolTip = "Copy to clipboard and close (⌘C) — keeps original file"

        self.saveButton = NSButton(title: "Save", target: nil, action: nil)
        self.saveButton.bezelStyle = .rounded
        self.saveButton.keyEquivalent = ""
        self.saveButton.contentTintColor = .systemBlue
        self.saveButton.toolTip = "Save PNG, copy to clipboard, and close (⌘S)"

        let topBarHeight: CGFloat = 44
        let subBarHeight: CGFloat = 36
        let chromeHeight = topBarHeight + subBarHeight + 2
        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
        let maxW = screenFrame.width * 0.86
        let maxH = screenFrame.height * 0.84 - chromeHeight
        let logicalW = CGFloat(image.width) / backingScale
        let logicalH = CGFloat(image.height) / backingScale
        let fit = min(1.0, min(maxW / max(1, logicalW), maxH / max(1, logicalH)))
        let contentRect = CGRect(
            x: 0,
            y: 0,
            width: max(960, logicalW * fit + 32),
            height: max(460, logicalH * fit + 32 + chromeHeight)
        )

        self.window = EditorWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        super.init()

        window.appearance = NSAppearance(named: .darkAqua)
        window.title = title
        window.minSize = NSSize(width: 920, height: 380)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        toolControl.target = self
        toolControl.action = #selector(toolChanged)
        styleControl.target = self
        styleControl.action = #selector(styleChanged)
        weightControl.target = self
        weightControl.action = #selector(weightChanged)
        backdropControl.target = self
        backdropControl.action = #selector(backdropChanged)
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        undoButton.target = self
        undoButton.action = #selector(undoAction)
        redoButton.target = self
        redoButton.action = #selector(redoAction)
        pinButton.target = self
        pinButton.action = #selector(pinAction)
        copyButton.target = self
        copyButton.action = #selector(copyAction)
        saveButton.target = self
        saveButton.action = #selector(saveAction)

        canvas.onChange = { [weak self] in
            self?.updateButtons()
        }
        window.onUndo = { [weak self] in self?.undoAction() }
        window.onRedo = { [weak self] in self?.redoAction() }
        window.onSave = { [weak self] in self?.saveAction() }
        window.onCopy = { [weak self] in self?.copyAction() }
        window.onEnter = { [weak self] in
            guard let self, self.canvas.hasPendingCrop else { return false }
            self.canvas.applyPendingCrop()
            return true
        }
        window.onEscape = { [weak self] in
            guard let self, self.canvas.hasPendingCrop else { return false }
            self.canvas.cancelPendingCrop()
            return true
        }
        window.onToolNumber = { [weak self] index in
            guard let self, let tool = AnnotationTool(rawValue: index) else { return }
            self.toolControl.selectedSegment = index
            self.canvas.tool = tool
        }

        buildLayout(topBarHeight: topBarHeight, subBarHeight: subBarHeight)
        selectSwatch(index: 0)
    }

    private func buildLayout(topBarHeight: CGFloat, subBarHeight: CGFloat) {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1).cgColor

        // Row 1: Primary Tools + Actions
        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        let spacer1 = NSView()
        spacer1.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let topStack = NSStackView(views: [toolControl, spacer1, undoButton, redoButton, pinButton, copyButton, saveButton])
        topStack.orientation = .horizontal
        topStack.alignment = .centerY
        topStack.spacing = 8
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(topStack)

        // Row 2: Color Swatches + Style (Clean/Sketch) + Weight (S/M/L) + Frame Backdrop
        let subBar = NSView()
        subBar.wantsLayer = true
        subBar.layer?.backgroundColor = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 1).cgColor
        subBar.translatesAutoresizingMaskIntoConstraints = false

        swatchButtons = EditorRenderer.swatchColors.enumerated().map { idx, item in
            SwatchButton(name: item.name, color: item.color) { [weak self] in
                self?.selectSwatch(index: idx)
            }
        }
        let swatchStack = NSStackView(views: swatchButtons + [colorWell])
        swatchStack.orientation = .horizontal
        swatchStack.alignment = .centerY
        swatchStack.spacing = 6

        let styleLabel = makeBarLabel("Style")
        let weightLabel = makeBarLabel("Size")
        let frameLabel = makeBarLabel("Frame")
        let spacer2 = NSView()
        spacer2.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let subStack = NSStackView(views: [
            swatchStack,
            makeSeparatorLine(),
            styleLabel, styleControl,
            makeSeparatorLine(),
            weightLabel, weightControl,
            makeSeparatorLine(),
            frameLabel, backdropControl,
            spacer2,
        ])
        subStack.orientation = .horizontal
        subStack.alignment = .centerY
        subStack.spacing = 8
        subStack.translatesAutoresizingMaskIntoConstraints = false
        subBar.addSubview(subStack)

        let sep1 = NSBox()
        sep1.boxType = .separator
        sep1.translatesAutoresizingMaskIntoConstraints = false

        let sep2 = NSBox()
        sep2.boxType = .separator
        sep2.translatesAutoresizingMaskIntoConstraints = false

        colorWell.translatesAutoresizingMaskIntoConstraints = false
        canvas.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(topBar)
        root.addSubview(sep1)
        root.addSubview(subBar)
        root.addSubview(sep2)
        root.addSubview(canvas)

        NSLayoutConstraint.activate([
            colorWell.widthAnchor.constraint(equalToConstant: 26),
            colorWell.heightAnchor.constraint(equalToConstant: 20),

            topStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            topStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            topStack.topAnchor.constraint(equalTo: topBar.topAnchor),
            topStack.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),

            subStack.leadingAnchor.constraint(equalTo: subBar.leadingAnchor, constant: 12),
            subStack.trailingAnchor.constraint(equalTo: subBar.trailingAnchor, constant: -12),
            subStack.topAnchor.constraint(equalTo: subBar.topAnchor),
            subStack.bottomAnchor.constraint(equalTo: subBar.bottomAnchor),

            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: topBarHeight),

            sep1.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            sep1.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep1.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            subBar.topAnchor.constraint(equalTo: sep1.bottomAnchor),
            subBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            subBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            subBar.heightAnchor.constraint(equalToConstant: subBarHeight),

            sep2.topAnchor.constraint(equalTo: subBar.bottomAnchor),
            sep2.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sep2.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            canvas.topAnchor.constraint(equalTo: sep2.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        window.contentView = root
    }

    private func makeBarLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeSeparatorLine() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 16),
        ])
        return v
    }

    private func selectSwatch(index: Int) {
        guard swatchButtons.indices.contains(index) else { return }
        for (i, btn) in swatchButtons.enumerated() {
            btn.setSelected(i == index)
        }
        let c = swatchButtons[index].swatchColor
        colorWell.color = c
        canvas.color = c
    }

    private func updateButtons() {
        undoButton.isEnabled = canvas.canUndo
        redoButton.isEnabled = canvas.canRedo
        backdropControl.selectedSegment = canvas.backdrop.rawValue
    }

    @objc private func toolChanged() {
        if let selected = AnnotationTool(rawValue: toolControl.selectedSegment) {
            canvas.tool = selected
        }
    }

    @objc private func styleChanged() {
        if let selected = AnnotationStyle(rawValue: styleControl.selectedSegment) {
            canvas.style = selected
        }
    }

    @objc private func weightChanged() {
        if let selected = StrokeWeight(rawValue: weightControl.selectedSegment) {
            canvas.strokeWeight = selected
        }
    }

    @objc private func backdropChanged() {
        if let selected = BackdropPreset(rawValue: backdropControl.selectedSegment) {
            canvas.setBackdrop(selected)
        }
    }

    @objc private func colorChanged() {
        for btn in swatchButtons { btn.setSelected(false) }
        canvas.color = colorWell.color
    }

    @objc private func undoAction() {
        canvas.undo()
    }

    @objc private func redoAction() {
        canvas.redo()
    }

    @objc private func pinAction() {
        canvas.commitActiveText()
        if canvas.hasPendingCrop { canvas.applyPendingCrop() }
        PinnedWindow.pin(image: canvas.renderedImage, sourceURL: url)
    }

    @objc private func saveAction() {
        canvas.commitActiveText()
        if canvas.hasPendingCrop { canvas.applyPendingCrop() }
        do {
            let savedURL = try Output.writePNG(canvas.renderedImage, to: url, overwrite: url != nil)
            self.url = savedURL
            window.title = savedURL.lastPathComponent
            Output.copyToClipboard(fileURL: savedURL)
            saveButton.title = "Saved ✓"
            scheduleClose()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Shotman"
            alert.informativeText = String(describing: error)
            alert.runModal()
        }
    }

    @objc private func copyAction() {
        canvas.commitActiveText()
        if canvas.hasPendingCrop { canvas.applyPendingCrop() }
        if Output.copyImage(canvas.renderedImage) {
            copyButton.title = "Copied ✓"
            scheduleClose()
        } else {
            copyButton.title = "Failed"
        }
    }

    private func scheduleClose() {
        closeTask?.cancel()
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.window.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        closeTask?.cancel()
        onClose(self)
    }
}
