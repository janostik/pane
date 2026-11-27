// Renders the app icon: a white squircle holding a window pane — a rounded frame split into four
// panes of faintly tinted glass, with a glint of light — drawn in GitHub's link blue with a soft
// glow, like its predecessors' "#" and "{}".
// Usage: swift scripts/make-icon.swift <output.appiconset> [scripts/icon.json]
// All lengths are fractions of the icon size.
import AppKit
import CoreImage

struct Params: Codable {
    var frame = 0.5         // width and height of the window frame
    var corner = 0.11       // corner radius of the frame
    var stroke = 0.06       // frame stroke width
    var mullion = 0.042     // width of the bars between the panes
    var glassTop = "#E3EEFF"
    var glassBottom = "#C9DDFB"
    var glintOpacity = 0.85 // the diagonal reflections on the glass
    var glowBlur = 0.045    // blur radius (sigma) of the glow
    var glowOpacity = 0.7
    var glowOffset = 0.025  // how far the glow sits below the frame
    var colorTop = "#4493F8"
    var colorBottom = "#0969DA"
    var bgTop = "#FFFFFF"
    var bgBottom = "#F0F5FC"
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let params: Params = CommandLine.arguments.count > 2
    ? try! JSONDecoder().decode(Params.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
    : Params()

func color(_ hex: String, alpha: CGFloat = 1) -> CGColor {
    let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return CGColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                   blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
}

func bitmap(_ s: CGFloat) -> CGContext {
    CGContext(data: nil, width: Int(s), height: Int(s), bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// The frame and the bars between the panes, filled with a vertical gradient.
func frameImage(size s: CGFloat) -> CGImage {
    let p = params
    let context = bitmap(s)
    let side = p.frame * s
    let box = CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
    let outer = CGPath(roundedRect: box.insetBy(dx: -p.stroke * s / 2, dy: -p.stroke * s / 2),
                       cornerWidth: p.corner * s + p.stroke * s / 2, cornerHeight: p.corner * s + p.stroke * s / 2, transform: nil)
    let shape = CGMutablePath()
    shape.addPath(outer)
    // Four panes cut out of the filled frame leave the frame and the cross between them.
    let inner = box.insetBy(dx: p.stroke * s / 2, dy: p.stroke * s / 2)
    let gap = p.mullion * s / 2
    let r = max(0, p.corner * s - p.stroke * s / 2)
    let paneRadius = r * 0.3
    for (x, y) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
        let pane = CGRect(x: x == 0 ? inner.minX : box.midX + gap, y: y == 0 ? inner.minY : box.midY + gap,
                          width: inner.width / 2 - gap, height: inner.height / 2 - gap)
        shape.addPath(panePath(pane, outerRadius: r, innerRadius: paneRadius, corner: (x, y)))
    }
    context.addPath(shape)
    context.clip(using: .evenOdd)
    let gradient = CGGradient(colorsSpace: nil, colors: [color(p.colorBottom), color(p.colorTop)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: box.minY), end: CGPoint(x: 0, y: box.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    return context.makeImage()!
}

/// A pane: its corner at the frame's corner follows the frame's curve, the other three are tighter.
func panePath(_ rect: CGRect, outerRadius: CGFloat, innerRadius: CGFloat, corner: (Int, Int)) -> CGPath {
    let path = CGMutablePath()
    let radii: [CGFloat] = [ // bottom-left, bottom-right, top-right, top-left
        corner == (0, 0) ? outerRadius : innerRadius,
        corner == (1, 0) ? outerRadius : innerRadius,
        corner == (1, 1) ? outerRadius : innerRadius,
        corner == (0, 1) ? outerRadius : innerRadius,
    ]
    path.move(to: CGPoint(x: rect.minX + radii[0], y: rect.minY))
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radii[1])
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radii[2])
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radii[3])
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: radii[0])
    path.closeSubpath()
    return path
}

/// Tinted glass behind the frame, with two diagonal glints of light across it.
func drawGlass(in context: CGContext, size s: CGFloat) {
    let p = params
    let side = p.frame * s
    let box = CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
    context.saveGState()
    context.addPath(CGPath(roundedRect: box, cornerWidth: p.corner * s, cornerHeight: p.corner * s, transform: nil))
    context.clip()
    let glass = CGGradient(colorsSpace: nil, colors: [color(p.glassBottom), color(p.glassTop)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(glass, start: CGPoint(x: 0, y: box.minY), end: CGPoint(x: 0, y: box.maxY), options: [])
    context.setFillColor(CGColor(gray: 1, alpha: p.glintOpacity))
    for (offset, width) in [(-0.02, 0.085), (0.1, 0.03)] {
        // A band from top-left to bottom-right, shifted along the other diagonal.
        let o = offset * s, w = width * s
        let band = CGMutablePath()
        band.move(to: CGPoint(x: box.minX + o - side, y: box.minY - side))
        band.addLine(to: CGPoint(x: box.minX + o - side + w, y: box.minY - side))
        band.addLine(to: CGPoint(x: box.maxX + o - side * 0.35 + w, y: box.maxY + side))
        band.addLine(to: CGPoint(x: box.maxX + o - side * 0.35, y: box.maxY + side))
        band.closeSubpath()
        context.addPath(band)
        context.fillPath()
    }
    context.restoreGState()
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824/1024 squircle, with a soft drop shadow.
    let inset = s * 100 / 1024
    let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let squircle = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.25))
    context.addPath(squircle)
    context.setFillColor(.white)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(squircle)
    context.clip()
    let background = CGGradient(colorsSpace: nil, colors: [color(params.bgBottom), color(params.bgTop)] as CFArray,
                                locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])

    // Glow: a blurred copy of the frame, slightly lower; then the glass, then the crisp frame.
    let frame = frameImage(size: s)
    let blurred = CIImage(cgImage: frame)
        .clampedToExtent()
        .applyingGaussianBlur(sigma: params.glowBlur * Double(s))
        .cropped(to: CGRect(x: 0, y: 0, width: s, height: s))
    let glow = CIContext().createCGImage(blurred, from: blurred.extent)!
    context.setAlpha(params.glowOpacity)
    context.draw(glow, in: CGRect(x: 0, y: -s * params.glowOffset, width: s, height: s))
    context.setAlpha(1)
    drawGlass(in: context, size: s)
    context.draw(frame, in: CGRect(x: 0, y: 0, width: s, height: s))
    context.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! render(points * scale).write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("Contents.json"))
