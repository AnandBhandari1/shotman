import AppKit
import CoreGraphics

@MainActor
final class EditorCanvasView: NSView, NSTextFieldDelegate {
    private struct Snapshot {
        let baseImage: CGImage
        let annotations: [Annotation]
        let backdrop: BackdropPreset
    }

    private enum CropHandle {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move, create
    }

    private(set) var baseImage: CGImage
    private(set) var annotatedImage: CGImage
    private(set) var renderedImage: CGImage
    private(set) var annotations: [Annotation] = []
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var nextSeed: UInt64 = 1

    var tool: AnnotationTool = .arrow {
        didSet {
            if tool != oldValue {
                commitActiveText()
                if oldValue == .crop {
                    cancelPendingCrop()
                }
            }
        }
    }

    var color: NSColor = EditorRenderer.swatchColors[0].color {
        didSet {
            textField?.textColor = color
        }
    }

    var style: AnnotationStyle = .clean
    var strokeWeight: StrokeWeight = .medium
    private(set) var backdrop: BackdropPreset = .none

    func setBackdrop(_ next: BackdropPreset, recordUndo: Bool = true) {
        guard next != backdrop else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        backdrop = next
        rebuildImages()
        updateCropBarPosition()
        onChange?()
        needsDisplay = true
    }

    var onChange: (() -> Void)?

    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var activePreviewSeed: UInt64 = 1
    private var activeStroke: [CGPoint] = []
    private var textField: NSTextField?
    private var textImageOrigin: CGPoint?

    // Adjustable crop box (in baseImage coordinates)
    private(set) var pendingCrop: CGRect?
    private var activeCropHandle: CropHandle?
    private var cropDragAnchor: CGPoint?
    private var cropInitialRect: CGRect?
    private let cropBar = NSVisualEffectView()
    private var cropBarInitialized = false

    var canUndo: Bool {
        textField != nil || pendingCrop != nil || !undoStack.isEmpty
    }

    var canRedo: Bool {
        !redoStack.isEmpty
    }

    var hasPendingCrop: Bool {
        pendingCrop != nil
    }

    private var nextCounterNumber: Int {
        let highest = annotations.compactMap { ann -> Int? in
            if case .counter(_, let n, _, _, _, _) = ann { return n }
            return nil
        }.max() ?? 0
        return highest + 1
    }

    override var isFlipped: Bool { true }

    init(image: CGImage) {
        self.baseImage = image
        self.annotatedImage = image
        self.renderedImage = image
        super.init(frame: .zero)
        setupCropBar()
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func setupCropBar() {
        guard !cropBarInitialized else { return }
        cropBarInitialized = true
        cropBar.material = .hudWindow
        cropBar.state = .active
        cropBar.wantsLayer = true
        cropBar.layer?.cornerRadius = 9
        cropBar.layer?.masksToBounds = true
        cropBar.layer?.borderWidth = 0.75
        cropBar.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        cropBar.isHidden = true

        let okBtn = NSButton(title: "Apply Crop ↵", target: self, action: #selector(applyPendingCropAction))
        okBtn.bezelStyle = .rounded
        okBtn.contentTintColor = .systemGreen

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelPendingCropAction))
        cancelBtn.bezelStyle = .rounded

        let stack = NSStackView(views: [okBtn, cancelBtn])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        cropBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cropBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cropBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: cropBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: cropBar.bottomAnchor),
        ])
        addSubview(cropBar)
    }

    override func layout() {
        super.layout()
        updateTextFieldLayout()
        updateCropBarPosition()
    }

    private func rebuildImages() {
        annotatedImage = EditorRenderer.renderAnnotations(base: baseImage, annotations: annotations)
        renderedImage = backdrop == .none
            ? annotatedImage
            : EditorRenderer.applyBackdrop(annotatedImage, preset: backdrop)
    }

    /// Fitted rect of `renderedImage` (including any backdrop padding) inside the view.
    private var canvasFrame: CGRect {
        let avail = bounds.insetBy(dx: 16, dy: 16)
        guard avail.width > 0, avail.height > 0 else { return .zero }
        let w = CGFloat(renderedImage.width)
        let h = CGFloat(renderedImage.height)
        guard w > 0, h > 0 else { return .zero }
        let scale = min(avail.width / w, avail.height / h)
        let fw = w * scale
        let fh = h * scale
        return CGRect(x: avail.midX - fw / 2, y: avail.midY - fh / 2, width: fw, height: fh)
    }

    /// Rect of the underlying `baseImage` inside the view (exact 1:1 with `canvasFrame` when backdrop == .none).
    var imageRect: CGRect {
        let cf = canvasFrame
        guard !cf.isEmpty else { return .zero }
        guard backdrop != .none else { return cf }
        let bw = CGFloat(baseImage.width)
        let bh = CGFloat(baseImage.height)
        let rw = CGFloat(renderedImage.width)
        let rh = CGFloat(renderedImage.height)
        guard rw > 0, rh > 0 else { return cf }
        let padX = (rw - bw) / 2
        let padY = (rh - bh) / 2
        let sx = cf.width / rw
        let sy = cf.height / rh
        return CGRect(x: cf.minX + padX * sx, y: cf.minY + padY * sy, width: bw * sx, height: bh * sy)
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

    private func viewRect(from imageRectValue: CGRect) -> CGRect {
        let a = viewPoint(from: imageRectValue.origin)
        let b = viewPoint(from: CGPoint(x: imageRectValue.maxX, y: imageRectValue.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func normalizedRect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func pushUndoSnapshot() {
        undoStack.append(Snapshot(baseImage: baseImage, annotations: annotations, backdrop: backdrop))
        redoStack.removeAll()
    }

    private func takeSeed() -> UInt64 {
        let s = nextSeed
        nextSeed &+= 1
        return s
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1).cgColor)
        ctx.fill(bounds)

        let cf = canvasFrame
        guard !cf.isEmpty else { return }

        ctx.saveGState()
        ctx.translateBy(x: 0, y: cf.minY + cf.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(renderedImage, in: cf)
        ctx.restoreGState()

        let r = imageRect
        let scale = r.width / CGFloat(baseImage.width)
        let metrics = EditorRenderer.metrics(for: baseImage, weight: strokeWeight)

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

        if let crop = pendingCrop {
            drawCropOverlay(in: ctx, cropInImage: crop, imageBoundsView: r)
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
                    lineWidth: metrics.lineWidth * scale,
                    style: style,
                    seed: activePreviewSeed
                )
            case .box:
                EditorRenderer.drawBox(
                    in: ctx,
                    rect: normalizedRect(vStart, vCurrent),
                    color: color,
                    lineWidth: metrics.lineWidth * scale,
                    style: style,
                    seed: activePreviewSeed
                )
            case .oval:
                EditorRenderer.drawOval(
                    in: ctx,
                    rect: normalizedRect(vStart, vCurrent),
                    color: color,
                    lineWidth: metrics.lineWidth * scale,
                    style: style,
                    seed: activePreviewSeed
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
            case .text, .counter, .highlight, .crop:
                break
            }
        }
    }

    private func drawCropOverlay(in ctx: CGContext, cropInImage: CGRect, imageBoundsView r: CGRect) {
        let cropRect = viewRect(from: cropInImage)
        guard cropRect.width >= 1, cropRect.height >= 1 else { return }

        // Dim exterior
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.58).cgColor)
        ctx.addRect(r)
        ctx.addRect(cropRect)
        ctx.fillPath(using: .evenOdd)

        // Rule-of-thirds guides
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1)
        for step in [1.0 / 3.0, 2.0 / 3.0] {
            let vx = cropRect.minX + cropRect.width * step
            ctx.move(to: CGPoint(x: vx, y: cropRect.minY))
            ctx.addLine(to: CGPoint(x: vx, y: cropRect.maxY))
            let hy = cropRect.minY + cropRect.height * step
            ctx.move(to: CGPoint(x: cropRect.minX, y: hy))
            ctx.addLine(to: CGPoint(x: cropRect.maxX, y: hy))
        }
        ctx.strokePath()

        // Crisp border
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.75)
        ctx.stroke(cropRect)

        // 8 draggable handles
        let handles = handlePoints(for: cropRect)
        for pt in handles.values {
            let hRect = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: hRect)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.65).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: hRect)
        }
        ctx.restoreGState()

        // Live dimensions badge
        let label = "\(Int(cropInImage.width.rounded())) × \(Int(cropInImage.height.rounded())) px" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let sz = label.size(withAttributes: attrs)
        let box = CGRect(
            x: cropRect.minX,
            y: max(r.minY + 4, cropRect.minY - sz.height - 10),
            width: sz.width + 12,
            height: sz.height + 6
        )
        NSColor(white: 0.08, alpha: 0.88).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }

    private func handlePoints(for rect: CGRect) -> [CropHandle: CGPoint] {
        [
            .topLeft: CGPoint(x: rect.minX, y: rect.minY),
            .top: CGPoint(x: rect.midX, y: rect.minY),
            .topRight: CGPoint(x: rect.maxX, y: rect.minY),
            .right: CGPoint(x: rect.maxX, y: rect.midY),
            .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY),
            .bottom: CGPoint(x: rect.midX, y: rect.maxY),
            .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY),
            .left: CGPoint(x: rect.minX, y: rect.midY),
        ]
    }

    private func hitTestCropHandle(viewPoint pt: CGPoint, cropInImage: CGRect) -> CropHandle? {
        let vr = viewRect(from: cropInImage)
        for (handle, center) in handlePoints(for: vr) {
            if hypot(pt.x - center.x, pt.y - center.y) <= 10 {
                return handle
            }
        }
        if vr.contains(pt) {
            return .move
        }
        return nil
    }

    private func updateCropBarPosition() {
        guard let crop = pendingCrop, tool == .crop else {
            cropBar.isHidden = true
            return
        }
        let vr = viewRect(from: crop)
        let barSize = cropBar.fittingSize
        var x = vr.midX - barSize.width / 2
        var y = vr.maxY + 10
        if y + barSize.height > bounds.maxY - 8 {
            y = max(bounds.minY + 8, vr.maxY - barSize.height - 10)
        }
        x = min(max(bounds.minX + 8, x), bounds.maxX - barSize.width - 8)
        cropBar.frame = CGRect(x: x.rounded(), y: y.rounded(), width: barSize.width, height: barSize.height)
        cropBar.isHidden = false
    }

    @objc private func applyPendingCropAction() {
        applyPendingCrop()
    }

    @objc private func cancelPendingCropAction() {
        cancelPendingCrop()
    }

    func applyPendingCrop() {
        guard let crop = pendingCrop else { return }
        let full = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let rect = crop.integral.intersection(full)
        pendingCrop = nil
        activeCropHandle = nil
        cropBar.isHidden = true
        guard rect.width >= 8, rect.height >= 8, let cropped = annotatedImage.cropping(to: rect) else {
            needsDisplay = true
            onChange?()
            return
        }
        pushUndoSnapshot()
        baseImage = cropped
        annotations = []
        rebuildImages()
        onChange?()
        needsDisplay = true
    }

    func cancelPendingCrop() {
        guard pendingCrop != nil else { return }
        pendingCrop = nil
        activeCropHandle = nil
        cropBar.isHidden = true
        onChange?()
        needsDisplay = true
    }

    // MARK: - Mouse handling

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let hadText = textField != nil
        commitActiveText()
        guard let imgPt = imagePoint(from: loc, clamp: true) else { return }

        if tool == .crop {
            if let existing = pendingCrop, let handle = hitTestCropHandle(viewPoint: loc, cropInImage: existing) {
                activeCropHandle = handle
                cropDragAnchor = imgPt
                cropInitialRect = existing
                return
            }
            guard imageRect.contains(loc) else { return }
            activeCropHandle = .create
            cropDragAnchor = imgPt
            cropInitialRect = CGRect(origin: imgPt, size: .zero)
            pendingCrop = CGRect(origin: imgPt, size: .zero)
            cropBar.isHidden = true
            needsDisplay = true
            return
        }

        guard imageRect.contains(loc) else { return }

        switch tool {
        case .text:
            if !hadText {
                beginTextInput(at: imgPt)
            }
        case .counter:
            let metrics = EditorRenderer.metrics(for: baseImage, weight: strokeWeight)
            let resolvedColor = color.usingColorSpace(.sRGB) ?? color
            pushUndoSnapshot()
            annotations.append(.counter(center: imgPt, number: nextCounterNumber, color: resolvedColor,
                                        radius: metrics.counterRadius, style: style, seed: takeSeed()))
            rebuildImages()
            onChange?()
            needsDisplay = true
        case .highlight:
            activeStroke = [imgPt]
            needsDisplay = true
        default:
            activePreviewSeed = takeSeed()
            dragStart = imgPt
            dragCurrent = imgPt
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        guard let imgPt = imagePoint(from: loc, clamp: true) else { return }

        if tool == .crop, let handle = activeCropHandle, let anchor = cropDragAnchor, let initial = cropInitialRect {
            let maxW = CGFloat(baseImage.width)
            let maxH = CGFloat(baseImage.height)
            let minDim: CGFloat = 12

            switch handle {
            case .create:
                pendingCrop = normalizedRect(anchor, imgPt)
            case .move:
                let dx = imgPt.x - anchor.x
                let dy = imgPt.y - anchor.y
                var nx = initial.minX + dx
                var ny = initial.minY + dy
                nx = min(max(0, nx), maxW - initial.width)
                ny = min(max(0, ny), maxH - initial.height)
                pendingCrop = CGRect(x: nx, y: ny, width: initial.width, height: initial.height)
            default:
                var left = initial.minX
                var right = initial.maxX
                var top = initial.minY
                var bottom = initial.maxY
                switch handle {
                case .topLeft: left = min(imgPt.x, right - minDim); top = min(imgPt.y, bottom - minDim)
                case .top: top = min(imgPt.y, bottom - minDim)
                case .topRight: right = max(imgPt.x, left + minDim); top = min(imgPt.y, bottom - minDim)
                case .right: right = max(imgPt.x, left + minDim)
                case .bottomRight: right = max(imgPt.x, left + minDim); bottom = max(imgPt.y, top + minDim)
                case .bottom: bottom = max(imgPt.y, top + minDim)
                case .bottomLeft: left = min(imgPt.x, right - minDim); bottom = max(imgPt.y, top + minDim)
                case .left: left = min(imgPt.x, right - minDim)
                default: break
                }
                pendingCrop = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
            updateCropBarPosition()
            needsDisplay = true
            return
        }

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
        if tool == .crop {
            activeCropHandle = nil
            cropDragAnchor = nil
            cropInitialRect = nil
            if let crop = pendingCrop, crop.width < 10 || crop.height < 10 {
                pendingCrop = nil
                cropBar.isHidden = true
            } else {
                updateCropBarPosition()
            }
            onChange?()
            needsDisplay = true
            return
        }

        if tool == .highlight {
            let stroke = activeStroke
            activeStroke = []
            if stroke.count >= 2 {
                let metrics = EditorRenderer.metrics(for: baseImage, weight: strokeWeight)
                let resolvedColor = color.usingColorSpace(.sRGB) ?? color
                pushUndoSnapshot()
                annotations.append(.highlight(points: stroke, color: resolvedColor, lineWidth: metrics.highlightWidth))
                rebuildImages()
                onChange?()
            }
            needsDisplay = true
            return
        }

        guard let start = dragStart, let end = dragCurrent else { return }
        dragStart = nil
        dragCurrent = nil

        let metrics = EditorRenderer.metrics(for: baseImage, weight: strokeWeight)
        let resolvedColor = color.usingColorSpace(.sRGB) ?? color
        var changed = false

        switch tool {
        case .arrow:
            if hypot(end.x - start.x, end.y - start.y) >= 4 {
                pushUndoSnapshot()
                annotations.append(.arrow(start: start, end: end, color: resolvedColor,
                                          lineWidth: metrics.lineWidth, style: style, seed: activePreviewSeed))
                changed = true
            }
        case .box:
            let rect = normalizedRect(start, end)
            if rect.width >= 3 && rect.height >= 3 {
                pushUndoSnapshot()
                annotations.append(.box(rect: rect, color: resolvedColor,
                                        lineWidth: metrics.lineWidth, style: style, seed: activePreviewSeed))
                changed = true
            }
        case .oval:
            let rect = normalizedRect(start, end)
            if rect.width >= 3 && rect.height >= 3 {
                pushUndoSnapshot()
                annotations.append(.oval(rect: rect, color: resolvedColor,
                                         lineWidth: metrics.lineWidth, style: style, seed: activePreviewSeed))
                changed = true
            }
        case .blur:
            let rect = normalizedRect(start, end)
            if rect.width >= 3 && rect.height >= 3 {
                pushUndoSnapshot()
                annotations.append(.blur(rect: rect, scale: metrics.blurScale))
                changed = true
            }
        case .redact:
            let rect = normalizedRect(start, end)
            if rect.width >= 3 && rect.height >= 3 {
                pushUndoSnapshot()
                annotations.append(.redact(rect: rect))
                changed = true
            }
        case .text, .counter, .highlight, .crop:
            break
        }

        if changed {
            rebuildImages()
            onChange?()
        }
        needsDisplay = true
    }

    // MARK: - Text input

    private func beginTextInput(at imgPt: CGPoint) {
        let tf = NSTextField()
        tf.isBordered = false
        tf.isBezeled = false
        tf.drawsBackground = true
        tf.backgroundColor = NSColor(white: 0.08, alpha: 0.85)
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 6
        tf.layer?.borderWidth = 1.5
        tf.layer?.borderColor = color.cgColor
        tf.focusRingType = .none
        tf.textColor = .white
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
        let fontSize = EditorRenderer.metrics(for: baseImage, weight: strokeWeight).fontSize * scale
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        tf.font = font
        let viewOrigin = viewPoint(from: origin)
        let measured = (tf.stringValue as NSString).size(withAttributes: [.font: font])
        let width = max(130, min(r.maxX - viewOrigin.x, measured.width + 26))
        let height = max(measured.height + 10, fontSize * 1.45)
        tf.frame = CGRect(x: viewOrigin.x - 4, y: viewOrigin.y - 2, width: max(48, width), height: height)
    }

    func commitActiveText() {
        guard let tf = textField, let origin = textImageOrigin else { return }
        let text = tf.stringValue
        tf.removeFromSuperview()
        textField = nil
        textImageOrigin = nil

        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let metrics = EditorRenderer.metrics(for: baseImage, weight: strokeWeight)
            let resolvedColor = color.usingColorSpace(.sRGB) ?? color
            pushUndoSnapshot()
            annotations.append(.text(origin: origin, text: text, color: resolvedColor, fontSize: metrics.fontSize, style: style))
            rebuildImages()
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

    // MARK: - Undo / Redo

    func undo() {
        if textField != nil {
            cancelActiveText()
            return
        }
        if pendingCrop != nil {
            cancelPendingCrop()
            return
        }
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(Snapshot(baseImage: baseImage, annotations: annotations, backdrop: backdrop))
        baseImage = prev.baseImage
        annotations = prev.annotations
        backdrop = prev.backdrop
        rebuildImages()
        updateCropBarPosition()
        needsDisplay = true
        onChange?()
    }

    func redo() {
        commitActiveText()
        cancelPendingCrop()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(baseImage: baseImage, annotations: annotations, backdrop: backdrop))
        baseImage = next.baseImage
        annotations = next.annotations
        backdrop = next.backdrop
        rebuildImages()
        updateCropBarPosition()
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
