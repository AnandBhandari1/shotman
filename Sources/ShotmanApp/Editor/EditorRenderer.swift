import AppKit
import CoreGraphics
import CoreImage

enum AnnotationTool: Int, CaseIterable {
    case arrow
    case box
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
        case .text: return "Text"
        case .counter: return "1·2·3"
        case .highlight: return "Mark"
        case .blur: return "Blur"
        case .redact: return "Redact"
        case .crop: return "Crop"
        }
    }
}

enum Annotation {
    case arrow(start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat)
    case box(rect: CGRect, color: NSColor, lineWidth: CGFloat)
    case text(origin: CGPoint, text: String, color: NSColor, fontSize: CGFloat)
    case counter(center: CGPoint, number: Int, color: NSColor, radius: CGFloat)
    case highlight(points: [CGPoint], color: NSColor, lineWidth: CGFloat)
    case blur(rect: CGRect, scale: CGFloat)
    case redact(rect: CGRect)
}

@MainActor
enum EditorRenderer {
    private static let ciContext = CIContext(options: nil)

    static func metrics(for image: CGImage) -> (lineWidth: CGFloat, fontSize: CGFloat, blurScale: CGFloat, counterRadius: CGFloat, highlightWidth: CGFloat) {
        let unit = max(1.0, min(CGFloat(image.width), CGFloat(image.height)) / 400.0)
        return (
            lineWidth: max(3.0, min(14.0, unit * 2.0)),
            fontSize: max(18.0, min(72.0, unit * 11.0)),
            blurScale: max(8.0, min(40.0, unit * 6.0)),
            counterRadius: max(14.0, min(38.0, unit * 9.5)),
            highlightWidth: max(16.0, min(54.0, unit * 10.0))
        )
    }

    static func render(base: CGImage, annotations: [Annotation]) -> CGImage {
        guard !annotations.isEmpty else { return base }
        let width = base.width
        let height = base.height
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        let preferredSpace = (base.colorSpace?.model == .rgb ? base.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else {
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
                ctx.fill(rect)
                ctx.restoreGState()

            case .highlight(let points, let color, let lineWidth):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawHighlight(in: ctx, points: points, color: color, lineWidth: lineWidth)
                ctx.restoreGState()

            case .box(let rect, let color, let lineWidth):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawBox(in: ctx, rect: rect, color: color, lineWidth: lineWidth)
                ctx.restoreGState()

            case .arrow(let start, let end, let color, let lineWidth):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                drawArrow(in: ctx, start: start, end: end, color: color, lineWidth: lineWidth)
                ctx.restoreGState()

            case .counter(let center, let number, let color, let radius):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                drawCounter(in: ctx, center: center, number: number, color: color, radius: radius)
                NSGraphicsContext.restoreGraphicsState()
                ctx.restoreGState()

            case .text(let origin, let text, let color, let fontSize):
                ctx.saveGState()
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                drawText(text, at: origin, color: color, fontSize: fontSize)
                NSGraphicsContext.restoreGraphicsState()
                ctx.restoreGState()
            }
        }

        return ctx.makeImage() ?? base
    }

    static func drawBox(in ctx: CGContext, rect: CGRect, color: NSColor, lineWidth: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(.miter)
        ctx.stroke(rect)
        ctx.restoreGState()
    }

    static func drawHighlight(in ctx: CGContext, points: [CGPoint], color: NSColor, lineWidth: CGFloat) {
        guard points.count >= 2 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.38).cgColor)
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

    static func drawCounter(in ctx: CGContext, center: CGPoint, number: Int, color: NSColor, radius: CGFloat) {
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: radius * 0.35, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(max(2.0, radius * 0.14))
        ctx.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
        ctx.restoreGState()

        let str = "\(number)" as NSString
        let font = NSFont.systemFont(ofSize: radius * 1.15, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attrs)
    }

    static func drawArrow(in ctx: CGContext, start: CGPoint, end: CGPoint, color: NSColor, lineWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 1 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(lineWidth * 3.8, min(length * 0.45, lineWidth * 5.0))
        let headWidth = headLength * 0.7
        let cosA = cos(angle)
        let sinA = sin(angle)
        let shaftEnd = CGPoint(
            x: end.x - cosA * headLength * 0.75,
            y: end.y - sinA * headLength * 0.75
        )

        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)

        if length > headLength * 0.75 {
            ctx.beginPath()
            ctx.move(to: start)
            ctx.addLine(to: shaftEnd)
            ctx.strokePath()
        }

        let baseCenter = CGPoint(x: end.x - headLength * cosA, y: end.y - headLength * sinA)
        let left = CGPoint(
            x: baseCenter.x - (headWidth / 2) * sinA,
            y: baseCenter.y + (headWidth / 2) * cosA
        )
        let right = CGPoint(
            x: baseCenter.x + (headWidth / 2) * sinA,
            y: baseCenter.y - (headWidth / 2) * cosA
        )

        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: left)
        ctx.addLine(to: right)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func drawText(_ text: String, at origin: CGPoint, color: NSColor, fontSize: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: color,
        ]
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }
}
