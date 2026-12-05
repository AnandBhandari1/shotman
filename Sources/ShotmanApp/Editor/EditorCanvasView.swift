import AppKit
import CoreGraphics

@MainActor
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    let baseImage: CGImage
    private(set) var renderedImage: CGImage?
    private(set) var annotations: [Annotation] = []

    var tool: AnnotationTool = .arrow {
        didSet {
            if tool != oldValue {
                commitActiveText()
            }
        }
    }

    var color: NSColor = .systemRed {
        didSet {
            textField?.textColor = color
        }
    }

    var onChange: (() -> Void)?

    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var textField: NSTextField?
    private var textImageOrigin: CGPoint?

    var canUndo: Bool {
        textField != nil || !annotations.isEmpty
    }

    override var isFlipped: Bool { true }

    init(image: CGImage) {
        self.baseImage = image
        self.renderedImage = image
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        updateTextFieldLayout()
    }

    var imageRect: CGRect {
        let avail = bounds.insetBy(dx: 12, dy: 12)
        guard avail.width > 0, avail.height > 0 else { return .zero }
        let imgW = CGFloat(baseImage.width)
        let imgH = CGFloat(baseImage.height)
        guard imgW > 0, imgH > 0 else { return .zero }
        let scale = min(avail.width / imgW, avail.height / imgH)
        let w = imgW * scale
        let h = imgH * scale
        return CGRect(x: avail.midX - w / 2, y: avail.midY - h / 2, width: w, height: h)
    }

    private func imagePoint(from viewPoint: CGPoint, clamp: Bool) -> CGPoint? {
        let r = imageRect
        guard r.width > 0, r.height > 0 else { return nil }
        let scale = r.width / CGFloat(baseImage.width)
        var x = (viewPoint.x - r.minX) / scale
        var y = (viewPoint.y - r.minY) / scale
        if clamp {
            x = min(max(0, x), CGFloat(baseImage.width))
            y = min(max(0, y), CGFloat(baseImage.height))
        }
        return CGPoint(x: x, y: y)
    }

    private func viewPoint(from imagePoint: CGPoint) -> CGPoint {
        let r = imageRect
        let scale = r.width / CGFloat(baseImage.width)
        return CGPoint(x: r.minX + imagePoint.x * scale, y: r.minY + imagePoint.y * scale)
    }

    private func normalizedRect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(white: 0.14, alpha: 1).cgColor)
        ctx.fill(bounds)

        let r = imageRect
        guard !r.isEmpty else { return }

        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.minY + r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        if let renderedImage {
            ctx.draw(renderedImage, in: r)
        }
        ctx.restoreGState()

        if let start = dragStart, let current = dragCurrent {
            let vStart = viewPoint(from: start)
            let vCurrent = viewPoint(from: current)
            let scale = r.width / CGFloat(baseImage.width)
            let metrics = EditorRenderer.metrics(for: baseImage)

            switch tool {
            case .arrow:
                EditorRenderer.drawArrow(
                    in: ctx,
                    start: vStart,
                    end: vCurrent,
                    color: color,
                    lineWidth: metrics.lineWidth * scale
                )
            case .box:
                EditorRenderer.drawBox(
                    in: ctx,
                    rect: normalizedRect(vStart, vCurrent),
                    color: color,
                    lineWidth: metrics.lineWidth * scale
                )
            case .blur:
                let blurRect = normalizedRect(vStart, vCurrent)
                ctx.saveGState()
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
                ctx.fill(blurRect)
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(1.5)
                ctx.stroke(blurRect)
                ctx.setStrokeColor(NSColor.white.cgColor)
                ctx.setLineDash(phase: 0, lengths: [5, 4])
                ctx.stroke(blurRect)
                ctx.restoreGState()
            case .redact:
                let redactRect = normalizedRect(vStart, vCurrent)
                ctx.saveGState()
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fill(redactRect)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
                ctx.setLineWidth(1)
                ctx.stroke(redactRect)
                ctx.restoreGState()
            case .text:
                break
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let hadText = textField != nil
        commitActiveText()
        guard imageRect.contains(loc), let imgPt = imagePoint(from: loc, clamp: true) else { return }

        if tool == .text {
            if !hadText {
                beginTextInput(at: imgPt)
            }
        } else {
            dragStart = imgPt
            dragCurrent = imgPt
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        let loc = convert(event.locationInWindow, from: nil)
        dragCurrent = imagePoint(from: loc, clamp: true)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart, let end = dragCurrent else { return }
        dragStart = nil
        dragCurrent = nil

        let metrics = EditorRenderer.metrics(for: baseImage)
        let resolvedColor = color.usingColorSpace(.sRGB) ?? color
        var added = false

        switch tool {
        case .arrow:
            if hypot(end.x - start.x, end.y - start.y) >= 3 {
                annotations.append(.arrow(start: start, end: end, color: resolvedColor, lineWidth: metrics.lineWidth))
                added = true
            }
        case .box:
            let rect = normalizedRect(start, end)
            if rect.width >= 2 || rect.height >= 2 {
                annotations.append(.box(rect: rect, color: resolvedColor, lineWidth: metrics.lineWidth))
                added = true
            }
        case .blur:
            let rect = normalizedRect(start, end)
            if rect.width >= 2 && rect.height >= 2 {
                annotations.append(.blur(rect: rect, scale: metrics.blurScale))
                added = true
            }
        case .redact:
            let rect = normalizedRect(start, end)
            if rect.width >= 2 && rect.height >= 2 {
                annotations.append(.redact(rect: rect))
                added = true
            }
        case .text:
            break
        }

        if added {
            renderedImage = EditorRenderer.render(base: baseImage, annotations: annotations)
            onChange?()
        }
        needsDisplay = true
    }

    private func beginTextInput(at imgPt: CGPoint) {
        let tf = NSTextField()
        tf.isBordered = false
        tf.isBezeled = false
        tf.drawsBackground = true
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        tf.focusRingType = .none
        tf.textColor = color
        tf.isEditable = true
        tf.isSelectable = true
        tf.delegate = self

        textField = tf
        textImageOrigin = imgPt
        addSubview(tf)
        updateTextFieldLayout()
        window?.makeFirstResponder(tf)
        onChange?()
    }

    private func updateTextFieldLayout() {
        guard let tf = textField, let origin = textImageOrigin else { return }
        let r = imageRect
        guard r.width > 0 else { return }
        let scale = r.width / CGFloat(baseImage.width)
        let fontSize = EditorRenderer.metrics(for: baseImage).fontSize * scale
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        tf.font = font
        let viewOrigin = viewPoint(from: origin)
        let measured = (tf.stringValue as NSString).size(withAttributes: [.font: font])
        let width = max(120, min(r.maxX - viewOrigin.x, measured.width + 24))
        let height = max(measured.height + 6, fontSize * 1.35)
        tf.frame = CGRect(x: viewOrigin.x - 2, y: viewOrigin.y, width: max(40, width), height: height)
    }

    func commitActiveText() {
        guard let tf = textField, let origin = textImageOrigin else { return }
        let text = tf.stringValue
        tf.removeFromSuperview()
        textField = nil
        textImageOrigin = nil

        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let metrics = EditorRenderer.metrics(for: baseImage)
            let resolvedColor = color.usingColorSpace(.sRGB) ?? color
            annotations.append(.text(origin: origin, text: text, color: resolvedColor, fontSize: metrics.fontSize))
            renderedImage = EditorRenderer.render(base: baseImage, annotations: annotations)
            needsDisplay = true
        }
        onChange?()
    }

    func cancelActiveText() {
        guard let tf = textField else { return }
        tf.removeFromSuperview()
        textField = nil
        textImageOrigin = nil
        onChange?()
    }

    func undo() {
        if textField != nil {
            cancelActiveText()
            return
        }
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        renderedImage = EditorRenderer.render(base: baseImage, annotations: annotations)
        needsDisplay = true
        onChange?()
    }

    func controlTextDidChange(_ obj: Notification) {
        updateTextFieldLayout()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveText()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveText()
            return true
        }
        return false
    }
}
