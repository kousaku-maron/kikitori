import MeetModel

/// A captured frame as 8-bit RGBA, row-major, top-left origin.
public struct RGBAImage: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8)) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            pixels[i * 4] = fill.0; pixels[i * 4 + 1] = fill.1; pixels[i * 4 + 2] = fill.2
        }
    }

    public func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }
}

/// Finds the speaker highlight: a colored rectangular ring around a tile. Filled shapes (buttons,
/// avatars), lines, and hairline borders are not rings and are skipped.
public struct HighlightDetector: Sendable {
    /// Hue range of the highlight in degrees (Meet's speaker ring is a light blue, around 215°).
    public var hue: ClosedRange<Double> = 190...240
    public var minSaturation: Double = 0.3
    public var minBrightness: Double = 0.5
    /// Ring thickness in pixels. A Retina capture doubles CSS pixels.
    public var thickness: ClosedRange<Double> = 2...16
    /// The smallest tile the ring can surround, in pixels.
    public var minSide = 40
    /// Share of the ring's pixels that must lie near the bounding box edge (rejects filled shapes).
    public var edgeShare = 0.9
    /// Share of each side's length the ring must cover (rejects lines and corners).
    public var sideCoverage = 0.6

    public init() {}

    public func isHighlight(_ c: (r: Int, g: Int, b: Int)) -> Bool {
        let r = Double(c.r) / 255, g = Double(c.g) / 255, b = Double(c.b) / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        guard mx >= minBrightness, mx > 0, (mx - mn) / mx >= minSaturation else { return false }
        let d = mx - mn
        var h: Double
        if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = 60 * ((b - r) / d + 2) }
        else { h = 60 * ((r - g) / d + 4) }
        if h < 0 { h += 360 }
        return hue.contains(h)
    }

    /// Rings in pixel coordinates of `image`.
    public func rings(in image: RGBAImage) -> [Rect] {
        let w = image.width, h = image.height
        var mask = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w where isHighlight(image.rgb(x, y)) { mask[y * w + x] = true } }

        var seen = [Bool](repeating: false, count: w * h)
        var found: [Rect] = []
        for start in 0..<(w * h) where mask[start] && !seen[start] {
            // Flood fill one 8-connected component.
            var stack = [start]
            seen[start] = true
            var pts: [Int] = []
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            while let p = stack.popLast() {
                pts.append(p)
                let px = p % w, py = p / w
                x0 = min(x0, px); x1 = max(x1, px); y0 = min(y0, py); y1 = max(y1, py)
                for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                    let nx = px + dx, ny = py + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let q = ny * w + nx
                    if mask[q] && !seen[q] { seen[q] = true; stack.append(q) }
                } }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            guard bw >= minSide, bh >= minSide else { continue }
            let t = Double(pts.count) / Double(2 * (bw + bh))   // mean ring thickness
            guard thickness.contains(t) else { continue }
            let band = Int(thickness.upperBound)
            var near = 0
            var top = Set<Int>(), bottom = Set<Int>(), left = Set<Int>(), right = Set<Int>()
            for p in pts {
                let px = p % w, py = p / w
                let isNear = px - x0 < band || x1 - px < band || py - y0 < band || y1 - py < band
                if isNear { near += 1 }
                if py - y0 < band { top.insert(px) }
                if y1 - py < band { bottom.insert(px) }
                if px - x0 < band { left.insert(py) }
                if x1 - px < band { right.insert(py) }
            }
            guard Double(near) / Double(pts.count) >= edgeShare else { continue }
            let covered = [top.count, bottom.count].allSatisfy { Double($0) / Double(bw) >= sideCoverage }
                && [left.count, right.count].allSatisfy { Double($0) / Double(bh) >= sideCoverage }
            guard covered else { continue }
            found.append(Rect(x: Double(x0), y: Double(y0), w: Double(bw), h: Double(bh)))
        }
        return found
    }
}
