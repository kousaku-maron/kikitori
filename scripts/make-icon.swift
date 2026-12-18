// Draws the app icon, an ear traced in one white stroke on black, and writes
// Resources/AppIcon.icns from the smooth style. Rerun after changing the drawing:
//   swift scripts/make-icon.swift [--style smooth|pen|retraced] [preview.png ...]
// Each preview gets a PNG at the size in its name (e.g. icon-1024.png, icon-32.png), in the
// style named before it. The pen and retraced styles are rougher drafts; only previews use them.
import AppKit

enum Style: String {
    /// One even line with a gentle wobble. The app icon.
    case smooth
    /// One fast pen stroke: tapered ends, pressure that swells and thins, dry streaks, one lift.
    case pen
    /// A light first pass, then a heavier second pass over it that drifts off and overshoots.
    case retraced
}

/// The stroke, in a 0...1 square (y down): from the root of the rim inside the ear, up and
/// over the top, down the back to the lobe, up the front to the opening, then the inner fold.
let points: [CGPoint] = [
    (0.45, 0.44), (0.38, 0.34), (0.40, 0.22), (0.52, 0.13), (0.65, 0.15), (0.73, 0.26),
    (0.74, 0.41), (0.69, 0.55), (0.62, 0.66), (0.60, 0.78), (0.53, 0.87), (0.43, 0.86),
    (0.38, 0.77), (0.41, 0.68), (0.48, 0.63), (0.56, 0.54), (0.59, 0.42), (0.55, 0.31),
].map { CGPoint(x: $0.0, y: $0.1) }

/// A Catmull-Rom curve through the points, nudged by a slow wobble. `seed` shifts the wobble
/// so two passes of the same line never sit on top of each other. Returns points in `rect`.
func curve(in rect: CGRect, steps: Int, seed: CGFloat = 0, wobble amount: CGFloat = 1, overshoot: CGFloat = 0) -> [CGPoint] {
    var dense: [CGPoint] = []
    let p = [points[0]] + points + [points[points.count - 1]]
    for i in 1..<(p.count - 2) {
        for step in 0..<steps {
            let t = CGFloat(step) / CGFloat(steps), t2 = t * t, t3 = t2 * t
            func axis(_ k: KeyPath<CGPoint, CGFloat>) -> CGFloat {
                0.5 * (2 * p[i][keyPath: k] + (-p[i - 1][keyPath: k] + p[i + 1][keyPath: k]) * t
                    + (2 * p[i - 1][keyPath: k] - 5 * p[i][keyPath: k] + 4 * p[i + 1][keyPath: k] - p[i + 2][keyPath: k]) * t2
                    + (-p[i - 1][keyPath: k] + 3 * p[i][keyPath: k] - 3 * p[i + 1][keyPath: k] + p[i + 2][keyPath: k]) * t3)
            }
            dense.append(CGPoint(x: axis(\.x), y: axis(\.y)))
        }
    }
    dense.append(points[points.count - 1])
    // The hand runs on past the last point.
    if overshoot > 0, let last = dense.last {
        let before = dense[dense.count - 4]
        let dx = last.x - before.x, dy = last.y - before.y, length = max(hypot(dx, dy), 1e-6)
        for k in 1...steps { dense.append(CGPoint(x: last.x + dx / length * overshoot * CGFloat(k) / CGFloat(steps),
                                                  y: last.y + dy / length * overshoot * CGFloat(k) / CGFloat(steps))) }
    }
    return dense.enumerated().map { n, point in
        let f = CGFloat(n) / CGFloat(dense.count) * 2 * .pi
        let x = amount * (0.009 * sin(f * 3.1 + 0.4 + seed) + 0.004 * sin(f * 7.3 + seed * 2))
        let y = amount * (0.008 * cos(f * 2.7 + 1.1 + seed) + 0.004 * sin(f * 6.1 + 2 + seed * 3))
        return CGPoint(x: rect.minX + (point.x + x) * rect.width, y: rect.maxY - (point.y + y) * rect.height)
    }
}

/// A fixed pseudo-random value in 0...1 for an integer pair.
func hash(_ a: Int, _ b: Int) -> CGFloat {
    var h = UInt64(bitPattern: Int64(a &* 73_856_093 ^ b &* 19_349_663))
    h = (h ^ (h >> 33)) &* 0xff51afd7ed558ccd
    h = (h ^ (h >> 33)) &* 0xc4ceb9fe1a85ec53
    return CGFloat((h ^ (h >> 33)) % 10_000) / 10_000
}

/// Value noise along the stroke: smooth in `x`, a different curve for each `row`.
func noise(_ x: CGFloat, row: Int) -> CGFloat {
    let i = Int(floor(x)), f = x - floor(x), s = f * f * (3 - 2 * f)
    return hash(i, row) * (1 - s) + hash(i + 1, row) * s
}

func bump(_ t: CGFloat, _ center: CGFloat, _ halfWidth: CGFloat) -> CGFloat {
    max(0, 1 - abs(t - center) / halfWidth)
}

/// Draws a line of varying width as parallel bristles, so a dry stretch breaks into streaks.
/// `width(t)` and `dryness(t)` take t in 0...1 along the line; `lift` is a gap where the pen leaves the paper.
func brush(_ line: [CGPoint], in context: CGContext, bristles: Int, seed: Int,
           width: (CGFloat) -> CGFloat, dryness: (CGFloat) -> CGFloat, lift: ClosedRange<CGFloat>? = nil) {
    context.setLineCap(.round)
    let count = line.count
    for k in 0..<bristles {
        // Across the stroke from -0.5 to 0.5, with a little jitter so the streaks are uneven.
        let across = bristles == 1 ? 0 : CGFloat(k) / CGFloat(bristles - 1) - 0.5 + (hash(k, seed) - 0.5) * 0.08
        for i in 0..<(count - 1) {
            let t = CGFloat(i) / CGFloat(count - 1)
            if let lift, lift.contains(t) { continue }
            // Edge bristles run dry first; noise decides where each one skips.
            let dry = dryness(t) * (0.6 + abs(across) * 0.9)
            if bristles > 1, noise(CGFloat(i) / 22, row: k + seed * 31) < dry { continue }
            let a = line[i], b = line[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y, length = max(hypot(dx, dy), 1e-6)
            let normal = CGPoint(x: -dy / length, y: dx / length)
            let w = width(t)
            let offset = across * w
            context.move(to: CGPoint(x: a.x + normal.x * offset, y: a.y + normal.y * offset))
            context.addLine(to: CGPoint(x: b.x + normal.x * offset, y: b.y + normal.y * offset))
            context.setLineWidth(bristles == 1 ? w : w / CGFloat(bristles) * 1.6)
            context.strokePath()
        }
    }
}

func drawEar(_ style: Style, in rect: CGRect, context: CGContext, size: Int) {
    let s = CGFloat(size)
    let small = size <= 64
    context.setStrokeColor(CGColor(gray: 1, alpha: 1))
    context.setLineJoin(.round)
    // Draw opaque inside a layer, then fade the layer once, so overlapping dabs don't brighten.
    func layer(alpha: CGFloat, _ body: () -> Void) {
        context.saveGState()
        context.setAlpha(alpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        context.endTransparencyLayer()
        context.restoreGState()
    }
    switch style {
    case .smooth:
        let line = curve(in: rect, steps: 12)
        context.addLines(between: line)
        // Thicker at small sizes so the line still reads at 16 and 32 px.
        context.setLineWidth(s * (small ? 0.05 : 0.034))
        context.setLineCap(.round)
        context.setAlpha(0.95)
        context.strokePath()
    case .pen:
        let base = s * (small ? 0.06 : 0.042)
        // Pressure: a quick start, swells on the long curves, a flicked-off end.
        let width: (CGFloat) -> CGFloat = { t in
            let taper = min(1, sqrt(t / 0.08)) * min(1, pow((1 - t) / 0.16, 0.7))
            let swell = 0.78 + 0.3 * sin(t * 2 * .pi * 2.2 + 0.6) + 0.12 * sin(t * 2 * .pi * 5.3)
            return max(base * 0.12, base * taper * swell)
        }
        let dryness: (CGFloat) -> CGFloat = { t in
            (small ? 0.25 : 1) * min(0.85, 0.75 * bump(t, 0.47, 0.07) + 0.9 * max(0, (t - 0.8) / 0.2) + 0.12)
        }
        layer(alpha: 0.96) {
            brush(curve(in: rect, steps: 24, seed: 0.3, wobble: 1.3, overshoot: 0.02), in: context,
                  bristles: small ? 1 : 11, seed: 1, width: width, dryness: dryness, lift: small ? nil : 0.615...0.632)
        }
    case .retraced:
        let base = s * (small ? 0.05 : 0.034)
        // First pass: a thin quick line that the second pass wanders off from and back onto.
        layer(alpha: small ? 0.6 : 0.85) {
            brush(curve(in: rect.offsetBy(dx: s * 0.012, dy: -s * 0.008), steps: 24, seed: 4.2, wobble: 2.6, overshoot: 0.015), in: context,
                  bristles: small ? 1 : 3, seed: 7,
                  width: { t in base * 0.36 * min(1, sqrt(t / 0.03)) * min(1, (1 - t) / 0.06) },
                  dryness: { t in small ? 0 : 0.1 + 0.5 * bump(t, 0.3, 0.08) })
        }
        // Second pass: heavier, presses harder on the rim, runs dry and overshoots at the end.
        layer(alpha: 0.96) {
            brush(curve(in: rect, steps: 24, seed: 0, wobble: 1.4, overshoot: 0.035), in: context,
                  bristles: small ? 1 : 9, seed: 3,
                  width: { t in
                      let taper = min(1, sqrt(t / 0.05)) * min(1, pow((1 - t) / 0.2, 0.8))
                      return max(base * 0.15, base * taper * (0.85 + 0.35 * sin(t * 2 * .pi * 1.6 + 1.2)))
                  },
                  dryness: { t in (small ? 0.2 : 1) * min(0.8, 0.1 + 0.6 * bump(t, 0.7, 0.08) + 0.8 * max(0, (t - 0.85) / 0.15)) },
                  lift: small ? nil : 0.355...0.37)
        }
    }
}

func render(size: Int, style: Style = .smooth) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    let s = CGFloat(size)
    // The macOS icon grid: a rounded square inset about 10% from the canvas.
    let tile = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil))
    context.setFillColor(CGColor(srgbRed: 0.04, green: 0.04, blue: 0.045, alpha: 1))
    context.fillPath()
    drawEar(style, in: tile.insetBy(dx: s * 0.02, dy: s * 0.02), context: context, size: size)
    return rep
}

func write(_ rep: NSBitmapImageRep, to path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    write(render(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png").path)
    write(render(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png").path)
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
precondition(iconutil.terminationStatus == 0, "iconutil failed")

var style = Style.smooth
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if argument == "--style" {
        guard let name = arguments.popFirst(), let next = Style(rawValue: name) else { fatalError("--style smooth|pen|retraced") }
        style = next
        continue
    }
    let digits = URL(fileURLWithPath: argument).deletingPathExtension().lastPathComponent.split(separator: "-").last
    write(render(size: digits.flatMap { Int($0) } ?? 1024, style: style), to: argument)
}
print("wrote Resources/AppIcon.icns")
