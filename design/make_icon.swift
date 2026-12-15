import AppKit
import CoreGraphics

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let cs = CGColorSpaceCreateDeviceRGB()
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }
typealias RGB = (CGFloat, CGFloat, CGFloat)
let violet: RGB = (0.56, 0.38, 1.00), pink: RGB = (1.00, 0.36, 0.62), orange: RGB = (1.00, 0.58, 0.22)
func mix(_ t: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
    let (a, b, u) = t < 0.5 ? (violet, pink, t * 2) : (pink, orange, (t - 0.5) * 2)
    return (a.0 + (b.0 - a.0) * u, a.1 + (b.1 - a.1) * u, a.2 + (b.2 - a.2) * u)
}

// Body: Apple's macOS grid - 824 pt squircle-ish rounded rect, with shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0, 0, 0, 0.45))
ctx.addPath(bodyPath); ctx.setFillColor(c(0.07, 0.07, 0.10)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [c(0.13, 0.11, 0.20), c(0.05, 0.05, 0.08)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// Soft color glows in the corners.
for (pt, col) in [(CGPoint(x: 230, y: 800), violet), (CGPoint(x: 800, y: 230), orange)] {
    let g = CGGradient(colorsSpace: cs, colors: [c(col.0, col.1, col.2, 0.30), c(col.0, col.1, col.2, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: pt, startRadius: 0, endCenter: pt, endRadius: 480, options: [])
}

// Background waveform: mirrored bars, colored violet -> pink -> orange.
let bars = 27
let x0: CGFloat = 196, x1: CGFloat = 828
var seed: UInt64 = 7
func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((seed >> 33) % 1000) / 1000 }
for i in 0..<bars {
    let t = CGFloat(i) / CGFloat(bars - 1)
    let x = x0 + (x1 - x0) * t
    let h = (90 + 210 * rnd()) * (0.55 + 0.45 * sin(t * .pi))
    let col = mix(t)
    let r = CGRect(x: x - 7, y: 512 - h / 2, width: 14, height: h)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 7, cornerHeight: 7, transform: nil))
    ctx.setFillColor(c(col.0, col.1, col.2, 0.28)); ctx.fillPath()
}

// Two crossfade curves: outgoing track falls, incoming track rises.
func curve(rising: Bool) -> CGPath {
    let p = CGMutablePath()
    let lo: CGFloat = 300, hi: CGFloat = 724
    p.move(to: CGPoint(x: 210, y: rising ? lo : hi))
    p.addCurve(to: CGPoint(x: 814, y: rising ? hi : lo),
               control1: CGPoint(x: 520, y: rising ? lo : hi),
               control2: CGPoint(x: 504, y: rising ? hi : lo))
    return p
}
func stroke(_ path: CGPath, from a: (CGFloat, CGFloat, CGFloat), to b: (CGFloat, CGFloat, CGFloat)) {
    let grad = CGGradient(colorsSpace: cs, colors: [c(a.0, a.1, a.2), c(b.0, b.1, b.2)] as CFArray, locations: [0, 1])!
    // glow
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: c(a.0 * 0.5 + b.0 * 0.5, a.1 * 0.5 + b.1 * 0.5, a.2 * 0.5 + b.2 * 0.5, 0.9))
    ctx.addPath(path); ctx.setLineWidth(48); ctx.setLineCap(.round)
    ctx.setStrokeColor(c(a.0 * 0.5 + b.0 * 0.5, a.1 * 0.5 + b.1 * 0.5, a.2 * 0.5 + b.2 * 0.5, 0.6)); ctx.strokePath()
    ctx.restoreGState()
    // gradient stroke
    ctx.saveGState()
    ctx.addPath(path); ctx.setLineWidth(48); ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(grad, start: CGPoint(x: 186, y: 512), end: CGPoint(x: 838, y: 512), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
stroke(curve(rising: false), from: violet, to: pink)
stroke(curve(rising: true), from: pink, to: orange)

// Crossfader knob where the curves meet.
let knob = CGRect(x: 512 - 44, y: 512 - 78, width: 88, height: 156)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: c(0, 0, 0, 0.6))
ctx.addPath(CGPath(roundedRect: knob, cornerWidth: 26, cornerHeight: 26, transform: nil))
ctx.setFillColor(c(0.96, 0.95, 0.98)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: knob, cornerWidth: 26, cornerHeight: 26, transform: nil)); ctx.clip()
let kg = CGGradient(colorsSpace: cs, colors: [c(1, 1, 1), c(0.80, 0.78, 0.86)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(kg, start: CGPoint(x: 512, y: knob.maxY), end: CGPoint(x: 512, y: knob.minY), options: [])
ctx.restoreGState()
ctx.addPath(CGPath(roundedRect: CGRect(x: 512 - 26, y: 509, width: 52, height: 6), cornerWidth: 3, cornerHeight: 3, transform: nil))
ctx.setFillColor(c(0.18, 0.15, 0.26)); ctx.fillPath()

// Fine top highlight on the body edge.
ctx.restoreGState()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(c(1, 1, 1, 0.10)); ctx.setLineWidth(3); ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "icon_1024.png"))
print("ok")
