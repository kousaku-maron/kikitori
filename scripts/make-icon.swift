// Draws the app icon, an ear traced in one rough white stroke on black, and writes
// Resources/AppIcon.icns. Rerun after changing the drawing:
//   swift scripts/make-icon.swift [preview.png ...]
// Each extra argument gets a PNG at the size in its name (e.g. icon-1024.png, icon-32.png).
import AppKit

/// The stroke, in a 0...1 square (y down): from the root of the rim inside the ear, up and
/// over the top, down the back to the lobe, up the front to the opening, then the inner fold.
let points: [CGPoint] = [
    (0.45, 0.44), (0.38, 0.34), (0.40, 0.22), (0.52, 0.13), (0.65, 0.15), (0.73, 0.26),
    (0.74, 0.41), (0.69, 0.55), (0.62, 0.66), (0.60, 0.78), (0.53, 0.87), (0.43, 0.86),
    (0.38, 0.77), (0.41, 0.68), (0.48, 0.63), (0.56, 0.54), (0.59, 0.42), (0.55, 0.31),
].map { CGPoint(x: $0.0, y: $0.1) }

/// Smooth Catmull-Rom curve through the points, nudged by a fixed wobble so it looks hand drawn.
func earPath(in rect: CGRect) -> CGPath {
    var dense: [CGPoint] = []
    let p = [points[0]] + points + [points[points.count - 1]]
    for i in 1..<(p.count - 2) {
        for step in 0..<12 {
            let t = CGFloat(step) / 12, t2 = t * t, t3 = t2 * t
            func axis(_ k: KeyPath<CGPoint, CGFloat>) -> CGFloat {
                0.5 * (2 * p[i][keyPath: k] + (-p[i - 1][keyPath: k] + p[i + 1][keyPath: k]) * t
                    + (2 * p[i - 1][keyPath: k] - 5 * p[i][keyPath: k] + 4 * p[i + 1][keyPath: k] - p[i + 2][keyPath: k]) * t2
                    + (-p[i - 1][keyPath: k] + 3 * p[i][keyPath: k] - 3 * p[i + 1][keyPath: k] + p[i + 2][keyPath: k]) * t3)
            }
            dense.append(CGPoint(x: axis(\.x), y: axis(\.y)))
        }
    }
    dense.append(points[points.count - 1])
    let path = CGMutablePath()
    for (n, point) in dense.enumerated() {
        let f = CGFloat(n) / CGFloat(dense.count) * 2 * .pi
        let wobble = CGPoint(x: 0.009 * sin(f * 3.1 + 0.4) + 0.004 * sin(f * 7.3),
                             y: 0.008 * cos(f * 2.7 + 1.1) + 0.004 * sin(f * 6.1 + 2))
        let q = CGPoint(x: rect.minX + (point.x + wobble.x) * rect.width,
                        y: rect.maxY - (point.y + wobble.y) * rect.height)
        if n == 0 { path.move(to: q) } else { path.addLine(to: q) }
    }
    return path
}

func render(size: Int) -> NSBitmapImageRep {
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
    context.addPath(earPath(in: tile.insetBy(dx: s * 0.02, dy: s * 0.02)))
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
    // Thicker at small sizes so the line still reads at 16 and 32 px.
    context.setLineWidth(s * (size <= 64 ? 0.05 : 0.034))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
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

for preview in CommandLine.arguments.dropFirst() {
    let digits = URL(fileURLWithPath: preview).deletingPathExtension().lastPathComponent.split(separator: "-").last
    write(render(size: digits.flatMap { Int($0) } ?? 1024), to: preview)
}
print("wrote Resources/AppIcon.icns")
