import Foundation

/// A small piece of a window, as 8-bit RGB rows from the top left.
public struct Pixels: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let rgb: [UInt8]

    /// Nil when the bytes do not fill the size.
    public init?(width: Int, height: Int, rgb: [UInt8]) {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        (self.width, self.height, self.rgb) = (width, height, rgb)
    }

    /// Whether a pixel lies in the circle that touches the picture's edges. Meet draws the
    /// microphone icon as a disc, so the pixels outside it belong to the person's camera image.
    public static func isInDisc(x: Int, y: Int, width: Int, height: Int, scale: Double = 1) -> Bool {
        let dx = (Double(x) + 0.5) / Double(width) * 2 - 1, dy = (Double(y) + 0.5) / Double(height) * 2 - 1
        return dx * dx + dy * dy <= scale * scale
    }
}

extension Pixels: Codable {
    private enum CodingKeys: String, CodingKey { case width = "w", height = "h", rgb }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let picture = Pixels(width: try values.decode(Int.self, forKey: .width), height: try values.decode(Int.self, forKey: .height),
                                    rgb: [UInt8](try values.decode(Data.self, forKey: .rgb))) else {
            throw DecodingError.dataCorruptedError(forKey: .rgb, in: values, debugDescription: "the bytes do not fill the size")
        }
        self = picture
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(width, forKey: .width)
        try values.encode(height, forKey: .height)
        try values.encode(Data(rgb), forKey: .rgb)
    }
}

/// What the microphone icon of a tile shows while that person is not muted, read from its pixels,
/// because the tree says nothing while the camera is on. It is a light blue disc with three dark blue
/// strokes, which are dots in silence and grow into bars with the voice (real Meet, 2026-12-19).
public enum MicIcon: Codable, Equatable, Sendable {
    /// `tallest` is the tallest stroke as a share of the disc, and `ink` the share of all strokes.
    /// Together they keep changing while someone speaks.
    case drawn(tallest: Double, ink: Double)
    /// Only the camera image is there. Meet draws the icon on the tile of the last speaker, and on
    /// another one only while sound comes in.
    case notDrawn

    /// Dots are 0.14 of the disc tall, and bars 0.29 to 0.57 (real Meet, 250 pictures).
    static let leastBar = 0.22

    public var hasSound: Bool { if case .drawn(let tallest, _) = self { tallest >= Self.leastBar } else { false } }

    public init(_ picture: Pixels) {
        let (w, h) = (picture.width, picture.height)
        var light: [Int?] = Array(repeating: nil, count: w * h)
        var inside = 0, blue = 0, brightest = 0
        for y in 0..<h {
            for x in 0..<w where Pixels.isInDisc(x: x, y: y, width: w, height: h, scale: 0.9) {
                let at = (y * w + x) * 3
                let (r, g, b) = (Int(picture.rgb[at]), Int(picture.rgb[at + 1]), Int(picture.rgb[at + 2]))
                inside += 1
                guard b >= g, b >= r + 24 else { continue }
                blue += 1
                light[y * w + x] = (r * 2 + g * 7 + b) / 10
                brightest = max(brightest, light[y * w + x]!)
            }
        }
        var strokes = 0, longest = 0
        for x in 0..<w {
            var run = 0
            for y in 0..<h {
                let isInk = light[y * w + x].map { $0 * 5 < brightest * 3 } ?? false
                run = isInk ? run + 1 : 0
                strokes += isInk ? 1 : 0
                longest = max(longest, run)
            }
        }
        // Half of the disc in ink is something else.
        let isIcon = inside > 0 && Double(blue) >= 0.9 * Double(inside) && brightest >= 150 && strokes > 0 && strokes * 2 < inside
        self = isIcon ? .drawn(tallest: Double(longest) / Double(h), ink: Double(strokes) / Double(inside)) : .notDrawn
    }
}
