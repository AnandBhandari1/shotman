import AppKit
import CoreGraphics

@MainActor
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    private struct Snapshot {
        let baseImage: CGImage
        let annotations: [Annotation]
    }

    private(set) var baseImage: CGImage
    private(set) var renderedImage: CGImage
    private(set) var annotations: [Annotation] = []
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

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
    private var activeStroke: [CGPoint] = []
    private var textField: NSTextField?
    private var textImageOrigin: CGPoint?

    var canUndo: Bool {
        textField != nil || !undoStack.isEmpty
    }

    var canRedo: Bool {
        !redoStack.isEmpty
    }

    private var nextCounterNumber: Int {
        let highest = annotations.compactMap { ann -> Int? in
            if case .counter(_, let n, _, _) = ann { return n }
            return nil
        }.max() ?? 0
        return highest + 1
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

    private func pushUndoSnapshot() {
        undoStack.append(Snapshot(baseImage: baseImage, annotations: annotations))
        redoStack.removeAll()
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
        ctx.draw(renderedImage, in: r)
        ctx.restoreGState()

        let scale = r.width / CGFloat(baseImage.width)
        let metrics = EditorRenderer.metrics(for: baseImage)

        if tool == .highlight, activeStroke.count >= 2 {
            let viewPts = activeStroke.map(viewPoint(from:))
            EditorRenderer.drawHighlight(
                in: ctx,
                points: viewPts,
                color: color,
                lineWidth: metrics.highlightWidth * scale
            )
            return
        }

        if let start = dragStart, let current = dragCurrent {
            let vStart = viewPoint(from: start)
            let vCurrent = viewPoint(from: current)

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
            case .crop:
                let cropRect = normalizedRect(vStart, vCurrent)
                ctx.saveGState()
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
                ctx.addRect(r)
                ctx.addRect(cropRect)
                ctx.fillPath(using: .evenOdd)
                ctx.setStrokeColor(NSColor.white.cgColor)
                ctx.setLineWidth(1.5)
                ctx.stroke(cropRect)
                ctx.restoreGState()

                let imgCrop = normalizedRect(start, current)
                let label = "\(Int(imgCrop.width)) × \(Int(imgCrop.height))" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.white,
                ]
                let sz = label.size(withAttributes: attrs)
                let box = CGRect(x: cropRect.minX, y: max(r.minY, cropRect.minY - sz.height - 8),
                                 width: sz.width + 10, height: sz.height + 6)
                NSColor.black.withAlphaComponent(0.82).setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                label.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 3), withAttributes: attrs)
            case .text, .counter, .highlight:
                break
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let hadText = textField != nil
        commitActiveText()
        guard imageRect.contains(loc), let imgPt = imagePoint(from: loc, clamp: true) else { return }

        switch tool {
        case .text:
            if !hadText {
                beginTextInput(at: imgPt)
            }
        case .counter:
            let metrics = EditorRenderer.metrics(for: baseImage)
            let resolvedColor = color.usingColorSpace(.sRGB) ?? color
            pushUndoSnapshot()
            annotations.append(.counter(center: imgPt, number: nextCounterNumber, color: resolvedColor, radius: metrics.counterRadius))
            renderedImage = EditorRenderer.render(base: baseImage, annotations: annotations)
            onChange?()
            needsDisplay = true
        case .highlight:
            activeStroke = [imgPt]
            needsDisplay = true
        default:
            dragStart = imgPt
            dragCurrent = imgPt
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        guard let imgPt = imagePoint(from: loc, clamp: true) else { return }
        if tool == .highlight {
            guard !activeStroke.isEmpty else { return }
            if let last = activeStroke.last, hypot(imgPt.x - last.x, imgPt.y - last.y) >= 2 {
                activeStroke.append(imgPt)
                needsDisplay = true
            }
            return
        }
        guard dragStart != nil else { return }
        dragCurrent = imgPt
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if tool == .highlight {
            let stroke = activeStroke
            activeStroke = []
            if stroke.count >= 2 {
                let metrics = EditorRenderer.metrics(for: baseImage)
                let resolvedColor = color.usingColorSpace(.sRGB) ?? color
                pushUndoSnapshot()
                annotations.append(.highlight(points: stroke, color: resolvedColor, lineWidth: metrics.highlightWidth))
                renderedImage = EditorRenderer.render(base: baseImage, annotations: annotations)
                onChange?()
            }
            needsDisplay = true
            return
        }

        guard let start = dragStart, let end = dragCurrent else { return }
        dragStart = nil
        dragCurrent = nil

        let metrics = EditorRenderer.metrics(for: baseImage)
        let resolvedColor = color.usingColorSpace(.sRGB) ?? color
        var changed = false

        switch tool {
        case .arrow:
            if hypot(end.x - start.x, end.y - start.y) >= 3 {
                pushUndoSnapshot()
                annotations.append(.arrow(start: start, end: end, color: resolvedColor, lineWidth: metrics.lineWidth))
                changed = true
            }
        case .box:
            let rect = normalizedRect(start, end)
            if rect.width >= 2 || rect.height >= 2 {
                pushUndoSnapshot()
                annotations.append(.box(rect: rect, color: resolvedColor, lineWidth: metrics.lineWidth))
                changed = true
            }
        case .blur:
            let rect = normalizedRect(start, end)
            if rect.width >= 2 && rect.height >= 2 {
                pushUndoSnapshot()
                annotations.append(.blur(rect: rect, scale: metrics.blurScale))
                changed = true
            }
        case .redact:
            let rect = normalizedRect(start, end)
            if rect.width >= 2 && rect.height >= 2 {
                pushUndoSnapshot()
                annotations.append(.redact(rect: rect))
                changed = true
            }
        case .crop:
            let rect = normalizedRect(start, end).integral
                .intersection(CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height))
            if rect.width >= 8, rect.height >= 8, let cropped = renderedImage.cropping(to: rect) {
                pushUndoSnapshot()
                baseImage = cropped
                annotations = []
                renderedImage = cropped
                onChange?()
                needsDisplay = true
                return
            }
        case .text, .counter, .highlight:
            break
        }

        if changed {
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
            pushUndoSnapshot()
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
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(Snapshot(baseImage: baseImage, annotations: annotations))
        baseImage = prev.baseImage
        annotations = prev.annotations
        renderedImage = EditorRenderer.render(base: baseImage, annotations: annotations)
        needsDisplay = true
        onChange?()
    }

    func redo() {
        commitActiveText()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(baseImage: baseImage, annotations: annotations))
        baseImage = next.baseImage
        annotations = next.annotations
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
