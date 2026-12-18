import Foundation
import MeetModel

/// One captured frame of the Meet window.
public struct CapturedFrame: Sendable {
    public var image: RGBAImage
    /// The window's frame in screen points, the space AX tile bounds use.
    public var window: Rect

    public init(image: RGBAImage, window: Rect) {
        self.image = image
        self.window = window
    }

    /// Pixels per point (2 on Retina).
    public var scale: Double { Double(image.width) / window.w }

    /// A pixel rect in this image, in screen points.
    public func toScreen(_ r: Rect) -> Rect {
        Rect(x: window.x + r.x / scale, y: window.y + r.y / scale, w: r.w / scale, h: r.h / scale)
    }
}

/// Reads text in part of an image. The macOS implementation uses Vision; tests use a stub.
public protocol TextRecognizer {
    func lines(in image: RGBAImage, region: Rect) -> [String]
}

public enum NamePicker {
    /// The participant a highlighted tile belongs to, from text read inside it: a known name if
    /// one appears, else the first line that looks like a name.
    public static func pick(lines: [String], known: [String]) -> String? {
        for name in known.sorted(by: { $0.count > $1.count }) where lines.contains(where: { $0.contains(name) }) {
            return name
        }
        return lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { (1...40).contains($0.count) && $0.contains(where: \.isLetter) }
    }
}

/// The screen analysis source: captures the Meet window, finds the highlight ring, and names the
/// tile inside it from AX tile bounds, or else by reading the name drawn on the tile.
public struct ScreenSpeakerSource: SpeakerSource {
    public let kind = SourceKind.screen
    private let capture: () -> CapturedFrame?
    private let tiles: () -> [Tile]
    private let known: () -> [String]
    private let recognizer: TextRecognizer?
    private let detector: HighlightDetector
    /// The least overlap between the ring and an AX tile for the tile to give the name.
    public var minOverlap = 0.5

    public init(capture: @escaping () -> CapturedFrame?, tiles: @escaping () -> [Tile] = { [] },
                known: @escaping () -> [String] = { [] }, recognizer: TextRecognizer? = nil,
                detector: HighlightDetector = HighlightDetector()) {
        self.capture = capture
        self.tiles = tiles
        self.known = known
        self.recognizer = recognizer
        self.detector = detector
    }

    public func verdict() -> SpeakerVerdict? {
        guard let frame = capture() else { return nil }
        let tiles = tiles()
        let known = known()
        var speaking: [String] = []
        for ring in detector.rings(in: frame.image) {
            let onScreen = frame.toScreen(ring)
            let byTile = tiles.compactMap { t in t.bounds.map { (t.name, $0.iou(onScreen)) } }
                .filter { $0.1 >= minOverlap }
                .max { $0.1 < $1.1 }?.0
            let name = byTile ?? recognizer.flatMap { NamePicker.pick(lines: $0.lines(in: frame.image, region: ring), known: known) }
            if let name, !speaking.contains(name) { speaking.append(name) }
        }
        var participants = known
        for t in tiles where !participants.contains(t.name) { participants.append(t.name) }
        for s in speaking where !participants.contains(s) { participants.append(s) }
        return SpeakerVerdict(source: .screen, participants: participants, speaking: speaking)
    }
}
