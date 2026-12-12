import AppKit
import CoreGraphics
import CoreImage

enum AnnotationTool: Int, CaseIterable {
    case arrow
    case box
    case oval
    case text
    case counter
    case highlight
    case blur
    case redact
    case crop

    var title: String {
        switch self {
        case .arrow: return "Arrow"
        case .box: return "Box"
        case .oval: return "Oval"
        case .text: return "Text"
        case .counter: return "1·2·3"
        case .highlight: return "Mark"
        case .blur: return "Blur"
        case .redact: return "Redact"
        case .crop: return "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: return "arrow.up.right"
        case .box: return "rectangle"
        case .oval: return "circle"
        case .text: return "textformat"
        case .counter: return "1.circle.fill"
        case .highlight: return "highlighter"
        case .blur: return "drop.halffull"
        case .redact: return "rectangle.fill"
        case .crop: return "crop"
        }
    }
}

enum AnnotationStyle: Int, CaseIterable {
    case clean
    case sketch

    var title: String {
        switch self {
        case .clean: return "Clean"
        case .sketch: return "Sketch"
        }
    }
}

enum StrokeWeight: Int, CaseIterable {
    case thin
    case medium
    case bold

    var title: String {
        switch self {
        case .thin: return "S"
        case .medium: return "M"
        case .bold: return "L"
        }
    }

    var multiplier: CGFloat {
        switch self {
        case .thin: return 0.65
        case .medium: return 1.0
        case .bold: return 1.6
        }
    }
}

enum BackdropPreset: Int, CaseIterable {
    case none
    case midnight
    case sunset
    case ocean
    case slate

    var title: String {
        switch self {
        case .none: return "None"
        case .midnight: return "Midnight"
        case .sunset: return "Sunset"
        case .ocean: return "Ocean"
        case .slate: return "Slate"
        }
    }

    var gradientColors: [CGColor] {
        switch self {
        case .none:
            return []
        case .midnight:
            return [
                NSColor(srgbRed: 0.04, green: 0.06, blue: 0.13, alpha: 1).cgColor,
                NSColor(srgbRed: 0.11, green: 0.12, blue: 0.30, alpha: 1).cgColor,
                NSColor(srgbRed: 0.25, green: 0.17, blue: 0.46, alpha: 1).cgColor,
            ]
        case .sunset:
            return [
                NSColor(srgbRed: 0.98, green: 0.36, blue: 0.24, alpha: 1).cgColor,
                NSColor(srgbRed: 0.86, green: 0.12, blue: 0.35, alpha: 1).cgColor,
                NSColor(srgbRed: 0.42, green: 0.10, blue: 0.38, alpha: 1).cgColor,
            ]
        case .ocean:
            return [
                NSColor(srgbRed: 0.05, green: 0.65, blue: 0.91, alpha: 1).cgColor,
                NSColor(srgbRed: 0.12, green: 0.25, blue: 0.68, alpha: 1).cgColor,
                NSColor(srgbRed: 0.08, green: 0.12, blue: 0.32, alpha: 1).cgColor,
            ]
        case .slate:
            return [
                NSColor(srgbRed: 0.20, green: 0.22, blue: 0.28, alpha: 1).cgColor,
                NSColor(srgbRed: 0.10, green: 0.11, blue: 0.15, alpha: 1).cgColor,
            ]
        }
    }
}

enum Annotation {
    case arrow(start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat, style: AnnotationStyle, seed: UInt64)
    case box(rect: CGRect, color: NSColor, lineWidth: CGFloat, style: AnnotationStyle, seed: UInt64)
    case oval(rect: CGRect, color: NSColor, lineWidth: CGFloat, style: AnnotationStyle, seed: UInt64)
    case text(origin: CGPoint, text: String, color: NSColor, fontSize: CGFloat, style: AnnotationStyle)
    case counter(center: CGPoint, number: Int, color: NSColor, radius: CGFloat, style: AnnotationStyle, seed: UInt64)
    case highlight(points: [CGPoint], color: NSColor, lineWidth: CGFloat)
    case blur(rect: CGRect, scale: CGFloat)
    case redact(rect: CGRect)
}

/// Deterministic PRNG so Excalidraw-style sketch strokes stay stable across redraws.
struct SketchRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func nextUnit() -> CGFloat {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return CGFloat(Double(z & 0xFFFF_FFFF) / Double(UInt32.max))
    }

    mutating func jitter(_ amplitude: CGFloat) -> CGFloat {
        (nextUnit() * 2.0 - 1.0) * amplitude
    }
}

@MainActor
enum EditorRenderer {
    private static let ciContext = CIContext(options: nil)

    static let swatchColors: [(name: String, color: NSColor)] = [
        ("Coral Red", NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1)),
        ("Amber", NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)),
        ("Emerald", NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)),
        ("Sky Blue", NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)),
        ("Violet", NSColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1)),
        ("White", NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)),
        ("Ink", NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)),
    ]

    static func metrics(for image: CGImage, weight: StrokeWeight = .medium) -> (
        lineWidth: CGFloat,
        fontSize: CGFloat,
        blurScale: CGFloat,
        counterRadius: CGFloat,
        highlightWidth: CGFloat
    ) {
        let unit = max(1.0, min(CGFloat(image.width), CGFloat(image.height)) / 400.0)
        let w = weight.multiplier
        return (
            lineWidth: max(2.5, min(20.0, unit * 2.2 * w)),
            fontSize: max(18.0, min(84.0, unit * 10.5 * (0.85 + 0.15 * w))),
            blurScale: max(8.0, min(40.0, unit * 6.0)),
            counterRadius: max(14.0, min(42.0, unit * 9.5 * (0.85 + 0.15 * w))),
            highlightWidth: max(14.0, min(64.0, unit * 10.0 * w))
        )
    }

    static func render(base: CGImage, annotations: [Annotation], backdrop: BackdropPreset = .none) -> CGImage {
        let annotated = renderAnnotations(base: base, annotations: annotations)
        guard backdrop != .none else { return annotated }
        return applyBackdrop(annotated, preset: backdrop)
    }

    static func renderAnnotations(base: CGImage, annotations: [Annotation]) -> CGImage {
        guard !annotations.isEmpty else { return base }
        let width = base.width
        let height = base.height
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let ctx = makeContext(width: width, height: height, preferredSpace: base.colorSpace) else {
            return base
        }

        ctx.interpolationQuality = .high
        ctx.draw(base, in: fullRect)

        for annotation in annotations {
            switch annotation {
            case .blur(let rect, let scale):
                guard let snapshot = ctx.makeImage() else { continue }
                let ciRect = CGRect(
                    x: rect.origin.x,
                    y: CGFloat(height) - rect.maxY,
                    width: rect.width,
                    height: rect.height
                ).intersection(fullRect).integral
                guard !ciRect.isEmpty else { continue }
                let cropped = CIImage(cgImage: snapshot).cropped(to: ciRect).clampedToExtent()
                let pixelated = cropped.applyingFilter(
                    "CIPixellate",
                    parameters: [
                        kCIInputScaleKey: scale,
                        kCIInputCenterKey: CIVector(x: ciRect.midX, y: ciRect.midY),
                    ]
                ).cropped(to: ciRect)
                if let blurred = ciContext.createCGImage(pixelated, from: ciRect) {
                    ctx.draw(blurred, in: ciRect)
                }

            case .redact(let rect):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                ctx.setFillColor(NSColor.black.cgColor)
                let path = CGPath(roundedRect: rect, cornerWidth: min(6, rect.width / 4), cornerHeight: min(6, rect.height / 4), transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()

            case .highlight(let points, let color, let lineWidth):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawHighlight(in: ctx, points: points, color: color, lineWidth: lineWidth)
                ctx.restoreGState()

            case .box(let rect, let color, let lineWidth, let style, let seed):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawBox(in: ctx, rect: rect, color: color, lineWidth: lineWidth, style: style, seed: seed)
                ctx.restoreGState()

            case .oval(let rect, let color, let lineWidth, let style, let seed):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawOval(in: ctx, rect: rect, color: color, lineWidth: lineWidth, style: style, seed: seed)
                ctx.restoreGState()

            case .arrow(let start, let end, let color, let lineWidth, let style, let seed):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawArrow(in: ctx, start: start, end: end, color: color, lineWidth: lineWidth, style: style, seed: seed)
                ctx.restoreGState()

            case .counter(let center, let number, let color, let radius, let style, let seed):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                drawCounter(in: ctx, center: center, number: number, color: color, radius: radius, style: style, seed: seed)
                NSGraphicsContext.restoreGraphicsState()
                ctx.restoreGState()

            case .text(let origin, let text, let color, let fontSize, let style):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                drawText(text, at: origin, color: color, fontSize: fontSize, style: style, in: ctx)
                NSGraphicsContext.restoreGraphicsState()
                ctx.restoreGState()
            }
        }

        return ctx.makeImage() ?? base
    }

    static func applyBackdrop(_ image: CGImage, preset: BackdropPreset) -> CGImage {
        let colors = preset.gradientColors
        guard !colors.isEmpty else { return image }
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let pad = max(44, min(140, (min(w, h) * 0.085).rounded()))
        let outW = Int((w + pad * 2).rounded())
        let outH = Int((h + pad * 2).rounded())
        guard let ctx = makeContext(width: outW, height: outH, preferredSpace: image.colorSpace) else { return image }

        let space = ctx.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(outH)),
                end: CGPoint(x: CGFloat(outW), y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        let target = CGRect(x: pad, y: pad, width: w, height: h)
        let radius = max(10, min(28, min(w, h) * 0.022))
        let rounded = CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Multi-layered studio drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -pad * 0.22), blur: pad * 0.55, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.addPath(rounded)
        ctx.fillPath()
        ctx.restoreGState()

        // Rounded image
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: target)
        ctx.restoreGState()

        // Crisp subtle glass highlight border
        ctx.saveGState()
        ctx.addPath(rounded)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(max(1.5, pad * 0.02))
        ctx.strokePath()
        ctx.restoreGState()

        return ctx.makeImage() ?? image
    }

    private static func makeContext(width: Int, height: Int, preferredSpace: CGColorSpace?) -> CGContext? {
        let space = (preferredSpace?.model == .rgb ? preferredSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
    }

    // MARK: - Box (Clean rounded + tint & shadow, or Excalidraw Sketch)

    static func drawBox(in ctx: CGContext, rect: CGRect, color: NSColor, lineWidth: CGFloat, style: AnnotationStyle, seed: UInt64) {
        guard rect.width >= 1, rect.height >= 1 else { return }
        let radius = min(max(6, lineWidth * 2.2), min(rect.width, rect.height) * 0.25)

        ctx.saveGState()
        // Subtle soft fill tint
        let fillPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(color.withAlphaComponent(0.08).cgColor)
        ctx.addPath(fillPath)
        ctx.fillPath()

        if style == .clean {
            ctx.setShadow(offset: CGSize(width: 0, height: max(1, lineWidth * 0.35)), blur: max(3, lineWidth * 1.1),
                          color: NSColor.black.withAlphaComponent(0.30).cgColor)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(fillPath)
            ctx.strokePath()
        } else {
            var rng = SketchRNG(seed: seed)
            ctx.setShadow(offset: CGSize(width: 0, height: max(1, lineWidth * 0.25)), blur: max(2, lineWidth * 0.8),
                          color: NSColor.black.withAlphaComponent(0.24).cgColor)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let corners = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY),
            ]
            for pass in 0..<2 {
                ctx.setLineWidth(pass == 0 ? lineWidth : lineWidth * 0.72)
                for i in 0..<4 {
                    let a = corners[i]
                    let b = corners[(i + 1) % 4]
                    drawSketchLine(in: ctx, from: a, to: b, roughness: max(1.4, lineWidth * 0.45), rng: &rng)
                }
            }
        }
        ctx.restoreGState()
    }

    // MARK: - Oval (Clean or Excalidraw Sketch)

    static func drawOval(in ctx: CGContext, rect: CGRect, color: NSColor, lineWidth: CGFloat, style: AnnotationStyle, seed: UInt64) {
        guard rect.width >= 1, rect.height >= 1 else { return }
        ctx.saveGState()
        ctx.setFillColor(color.withAlphaComponent(0.08).cgColor)
        ctx.fillEllipse(in: rect)

        if style == .clean {
            ctx.setShadow(offset: CGSize(width: 0, height: max(1, lineWidth * 0.35)), blur: max(3, lineWidth * 1.1),
                          color: NSColor.black.withAlphaComponent(0.30).cgColor)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.strokeEllipse(in: rect)
        } else {
            var rng = SketchRNG(seed: seed)
            ctx.setShadow(offset: CGSize(width: 0, height: max(1, lineWidth * 0.25)), blur: max(2, lineWidth * 0.8),
                          color: NSColor.black.withAlphaComponent(0.24).cgColor)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let rx = rect.width / 2
            let ry = rect.height / 2
            let cx = rect.midX
            let cy = rect.midY
            let rough = max(1.4, min(min(rx, ry) * 0.08, lineWidth * 0.55))
            let steps = 20
            for pass in 0..<2 {
                ctx.setLineWidth(pass == 0 ? lineWidth : lineWidth * 0.72)
                let startAngle = rng.nextUnit() * .pi * 2
                let overshoot: CGFloat = pass == 0 ? 0.22 : 0.12
                let total = CGFloat.pi * 2 + overshoot
                var pts: [CGPoint] = []
                for i in 0...steps {
                    let t = startAngle + total * CGFloat(i) / CGFloat(steps)
                    let px = cx + cos(t) * (rx + rng.jitter(rough))
                    let py = cy + sin(t) * (ry + rng.jitter(rough))
                    pts.append(CGPoint(x: px, y: py))
                }
                strokeSmoothCurve(in: ctx, points: pts)
            }
        }
        ctx.restoreGState()
    }

    // MARK: - Arrow (Clean barbed chevron or Excalidraw Sketch)

    static func drawArrow(in ctx: CGContext, start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat, style: AnnotationStyle, seed: UInt64) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let angle = atan2(dy, dx)
        let cosA = cos(angle)
        let sinA = sin(angle)

        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setShadow(offset: CGSize(width: 0, height: max(1, lineWidth * 0.35)), blur: max(3, lineWidth * 1.1),
                      color: NSColor.black.withAlphaComponent(0.32).cgColor)

        if style == .clean {
            // Sleek barbed chevron arrowhead (CleanShot / Mermaid style)
            let headLength = max(lineWidth * 3.6, min(length * 0.42, lineWidth * 5.2))
            let headHalfWidth = headLength * 0.46
            let notchBack = headLength * 0.76
            let shaftEnd = CGPoint(x: end.x - cosA * notchBack, y: end.y - sinA * notchBack)

            if length > notchBack {
                ctx.setLineWidth(lineWidth)
                ctx.beginPath()
                ctx.move(to: start)
                ctx.addLine(to: shaftEnd)
                ctx.strokePath()
            }

            let baseCenter = CGPoint(x: end.x - headLength * cosA, y: end.y - headLength * sinA)
            let left = CGPoint(x: baseCenter.x - headHalfWidth * sinA, y: baseCenter.y + headHalfWidth * cosA)
            let right = CGPoint(x: baseCenter.x + headHalfWidth * sinA, y: baseCenter.y - headHalfWidth * cosA)

            ctx.beginPath()
            ctx.move(to: end)
            ctx.addLine(to: left)
            ctx.addLine(to: shaftEnd)
            ctx.addLine(to: right)
            ctx.closePath()
            ctx.fillPath()
        } else {
            // Excalidraw hand-drawn open V-arrow with subtle organic curve
            var rng = SketchRNG(seed: seed)
            let rough = max(1.5, lineWidth * 0.48)
            let headLen = max(lineWidth * 3.8, min(length * 0.38, lineWidth * 5.4))
            let spread: CGFloat = 0.56 // ~32 deg

            for pass in 0..<2 {
                ctx.setLineWidth(pass == 0 ? lineWidth : lineWidth * 0.72)
                drawSketchLine(in: ctx, from: start, to: end, roughness: rough, rng: &rng)
            }
            let leftTip = CGPoint(x: end.x - cos(angle - spread) * headLen, y: end.y - sin(angle - spread) * headLen)
            let rightTip = CGPoint(x: end.x - cos(angle + spread) * headLen, y: end.y - sin(angle + spread) * headLen)
            for pass in 0..<2 {
                ctx.setLineWidth(pass == 0 ? lineWidth : lineWidth * 0.74)
                drawSketchLine(in: ctx, from: end, to: leftTip, roughness: rough * 0.7, rng: &rng)
                drawSketchLine(in: ctx, from: end, to: rightTip, roughness: rough * 0.7, rng: &rng)
            }
        }
        ctx.restoreGState()
    }

    private static func drawSketchLine(in ctx: CGContext, from a: CGPoint, to b: CGPoint, roughness: CGFloat, rng: inout SketchRNG) {
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len >= 1 else { return }
        let bow = min(roughness * 1.4, len * 0.025)
        let nx = -(b.y - a.y) / len
        let ny = (b.x - a.x) / len
        let mid1 = CGPoint(
            x: a.x + (b.x - a.x) * 0.33 + nx * rng.jitter(bow) + rng.jitter(roughness * 0.4),
            y: a.y + (b.y - a.y) * 0.33 + ny * rng.jitter(bow) + rng.jitter(roughness * 0.4)
        )
        let mid2 = CGPoint(
            x: a.x + (b.x - a.x) * 0.67 + nx * rng.jitter(bow) + rng.jitter(roughness * 0.4),
            y: a.y + (b.y - a.y) * 0.67 + ny * rng.jitter(bow) + rng.jitter(roughness * 0.4)
        )
        let p0 = CGPoint(x: a.x + rng.jitter(roughness * 0.45), y: a.y + rng.jitter(roughness * 0.45))
        let p3 = CGPoint(x: b.x + rng.jitter(roughness * 0.45), y: b.y + rng.jitter(roughness * 0.45))

        ctx.beginPath()
        ctx.move(to: p0)
        ctx.addCurve(to: p3, control1: mid1, control2: mid2)
        ctx.strokePath()
    }

    private static func strokeSmoothCurve(in ctx: CGContext, points: [CGPoint]) {
        guard points.count >= 3 else { return }
        ctx.beginPath()
        ctx.move(to: points[0])
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            ctx.addQuadCurve(to: mid, control: points[i])
        }
        if let last = points.last {
            ctx.addLine(to: last)
        }
        ctx.strokePath()
    }

    // MARK: - Highlight

    static func drawHighlight(in ctx: CGContext, points: [CGPoint], color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 2 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.36).cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: points[0])
        for pt in points.dropFirst() {
            ctx.addLine(to: pt)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Step Counter

    static func drawCounter(in ctx: CGContext, center: CGPoint, number: Int, color: NSColor, radius: CGFloat, style: AnnotationStyle, seed: UInt64) {
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: max(2, radius * 0.14)), blur: radius * 0.42,
                      color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(max(2.0, radius * 0.14))
        if style == .sketch {
            var rng = SketchRNG(seed: seed)
            let steps = 16
            var pts: [CGPoint] = []
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps) * .pi * 2 + 0.15
                pts.append(CGPoint(
                    x: center.x + cos(t) * (radius - 1 + rng.jitter(radius * 0.05)),
                    y: center.y + sin(t) * (radius - 1 + rng.jitter(radius * 0.05))
                ))
            }
            strokeSmoothCurve(in: ctx, points: pts)
        } else {
            ctx.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
        }
        ctx.restoreGState()

        let textColor = isLightColor(color) ? NSColor(white: 0.1, alpha: 1) : NSColor.white
        let str = "\(number)" as NSString
        let font = NSFont.systemFont(ofSize: radius * 1.15, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let size = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
    }

    // MARK: - Text Callout Pill

    static func drawText(_ text: String, at origin: CGPoint, color: NSColor, fontSize: CGFloat, style: AnnotationStyle, in ctx: CGContext) {
        let font: NSFont = style == .sketch
            ? (NSFont(name: "MarkerFelt-Thin", size: fontSize * 1.06) ?? NSFont.systemFont(ofSize: fontSize, weight: .semibold))
            : NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let light = isLightColor(color)
        let pillFill = light ? NSColor(white: 0.08, alpha: 0.82) : NSColor(white: 0.08, alpha: 0.84)
        let textColor = light ? color : NSColor.white

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
        ]
        let str = text as NSString
        let textSize = str.size(withAttributes: attrs)
        let padX = max(8, fontSize * 0.38)
        let padY = max(4, fontSize * 0.20)
        let pillRect = CGRect(
            x: origin.x - padX,
            y: origin.y - padY,
            width: textSize.width + padX * 2,
            height: textSize.height + padY * 2
        )
        let radius = min(14, pillRect.height * 0.34)
        let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: max(2, fontSize * 0.10)), blur: max(4, fontSize * 0.28),
                      color: NSColor.black.withAlphaComponent(0.36).cgColor)
        ctx.setFillColor(pillFill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(max(1.8, fontSize * 0.08))
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        str.draw(at: origin, withAttributes: attrs)
    }

    private static func isLightColor(_ color: NSColor) -> Bool {
        guard let c = color.usingColorSpace(.sRGB) else { return false }
        let luminance = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return luminance > 0.72
    }
}
