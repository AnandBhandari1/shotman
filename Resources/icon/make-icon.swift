import AppKit
let args = CommandLine.arguments
let size = CGFloat(Int(args[1])!)
let mono = args[3] == "mono"
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = ns
let inset = mono ? size * 0.04 : size * 0.1
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
let font = NSFont.systemFont(ofSize: rect.width * 0.46, weight: .heavy)
let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white, .kern: -rect.width * 0.01]
let text = NSAttributedString(string: "SM", attributes: attr)
let ts = text.size()
let tp = CGPoint(x: rect.midX - ts.width / 2, y: rect.midY - ts.height / 2 + font.descender * 0.0 - (font.capHeight - ts.height) * 0 - rect.height * 0.01)
if mono {
  NSColor.black.setFill(); path.fill()
  ctx.setBlendMode(.destinationOut)
  text.draw(at: tp)
} else {
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
  NSColor.black.setFill(); path.fill()
  ctx.restoreGState()
  path.addClip()
  NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.36, blue: 0.24, alpha: 1), NSColor(srgbRed: 0.86, green: 0.12, blue: 0.35, alpha: 1)])!.draw(in: rect, angle: -90)
  text.draw(at: tp)
}
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
