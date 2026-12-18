import MeetModel
import MeetScreen
import XCTest

/// Synthetic frames: a dark call view with gray tiles, drawn in pixels. Real Meet screenshots come
/// later, from the owner's recording session.
struct Canvas {
    var image = RGBAImage(width: 640, height: 360, fill: (32, 33, 36))

    mutating func fill(_ r: Rect, _ c: (UInt8, UInt8, UInt8)) {
        for y in Int(r.y)..<Int(r.y + r.h) { for x in Int(r.x)..<Int(r.x + r.w) {
            let i = (y * image.width + x) * 4
            image.pixels[i] = c.0; image.pixels[i + 1] = c.1; image.pixels[i + 2] = c.2
        } }
    }

    /// A ring of `t` pixels just inside `r`.
    mutating func ring(_ r: Rect, _ t: Double, _ c: (UInt8, UInt8, UInt8)) {
        fill(Rect(x: r.x, y: r.y, w: r.w, h: t), c)
        fill(Rect(x: r.x, y: r.y + r.h - t, w: r.w, h: t), c)
        fill(Rect(x: r.x, y: r.y, w: t, h: r.h), c)
        fill(Rect(x: r.x + r.w - t, y: r.y, w: t, h: r.h), c)
    }
}

let meetBlue: (UInt8, UInt8, UInt8) = (138, 180, 248)
let tileGray: (UInt8, UInt8, UInt8) = (60, 64, 67)
let tileRects = [Rect(x: 10, y: 20, w: 200, h: 150), Rect(x: 220, y: 20, w: 200, h: 150), Rect(x: 430, y: 20, w: 200, h: 150)]

func callView(ringOn: [Int], thickness: Double = 4, color: (UInt8, UInt8, UInt8) = meetBlue) -> RGBAImage {
    var c = Canvas()
    for r in tileRects { c.fill(r, tileGray) }
    for i in ringOn { c.ring(tileRects[i], thickness, color) }
    return c.image
}

final class HighlightTests: XCTestCase {
    let detector = HighlightDetector()

    func testFindsTheRingAroundTheSpeakingTile() {
        XCTAssertEqual(detector.rings(in: callView(ringOn: [1])), [tileRects[1]])
    }

    func testFindsTwoRings() {
        XCTAssertEqual(detector.rings(in: callView(ringOn: [0, 2])).map(\.x).sorted(), [10, 430])
    }

    func testNoRingNoSpeaker() {
        XCTAssertEqual(detector.rings(in: callView(ringOn: [])), [])
    }

    func testIgnoresFilledBlueShapesLinesAndHairlines() {
        var c = Canvas()
        for r in tileRects { c.fill(r, tileGray) }
        c.fill(Rect(x: 30, y: 200, w: 80, h: 80), meetBlue)            // a filled avatar or button
        c.fill(Rect(x: 150, y: 220, w: 300, h: 4), meetBlue)           // a progress bar
        c.ring(Rect(x: 470, y: 190, w: 120, h: 120), 1, meetBlue)      // a 1 px focus border
        c.fill(Rect(x: 220, y: 20, w: 200, h: 4), meetBlue)            // one side only
        XCTAssertEqual(detector.rings(in: c.image), [])
    }

    func testIgnoresRingsOfOtherColors() {
        XCTAssertEqual(detector.rings(in: callView(ringOn: [1], color: (200, 200, 200))), [], "white or gray")
        XCTAssertEqual(detector.rings(in: callView(ringOn: [1], color: (230, 60, 50))), [], "red")
    }

    func testThickRetinaRing() {
        XCTAssertEqual(detector.rings(in: callView(ringOn: [2], thickness: 8)), [tileRects[2]])
    }
}

final class ScreenSourceTests: XCTestCase {
    struct StubReader: TextRecognizer {
        var text: [String]
        func lines(in image: RGBAImage, region: Rect) -> [String] { text }
    }

    // The window sits at (100, 50) on screen and the capture is Retina-like (2 px per point), so
    // pixel tile rects map to AX bounds at half size, offset by the window origin.
    func screenTiles(_ names: [String]) -> [Tile] {
        zip(names, tileRects).map { n, r in Tile(name: n, bounds: Rect(x: 100 + r.x / 2, y: 50 + r.y / 2, w: r.w / 2, h: r.h / 2)) }
    }

    func frame(ringOn: [Int]) -> CapturedFrame {
        CapturedFrame(image: callView(ringOn: ringOn), window: Rect(x: 100, y: 50, w: 320, h: 180))
    }

    func testNamesTheRingFromAXTileBounds() {
        let tiles = screenTiles(["Alice", "Bob", "Carol"])
        let source = ScreenSpeakerSource(capture: { self.frame(ringOn: [1]) }, tiles: { tiles })
        XCTAssertEqual(source.verdict()?.speaking, ["Bob"])
        XCTAssertEqual(source.verdict()?.participants, ["Alice", "Bob", "Carol"])
    }

    func testFallsBackToReadingTheNameOnTheTile() {
        let source = ScreenSpeakerSource(capture: { self.frame(ringOn: [2]) }, known: { ["Alice Example", "Carol Example"] },
                                         recognizer: StubReader(text: ["12:01", "Carol Example"]))
        XCTAssertEqual(source.verdict()?.speaking, ["Carol Example"])
    }

    func testNoCaptureMeansCannotTell() {
        XCTAssertNil(ScreenSpeakerSource(capture: { nil }).verdict())
    }

    func testPickNamePrefersKnownNames() {
        XCTAssertEqual(NamePicker.pick(lines: ["山田 花子さん"], known: ["山田 花子"]), "山田 花子")
        XCTAssertEqual(NamePicker.pick(lines: ["", "Dana"], known: []), "Dana")
        XCTAssertNil(NamePicker.pick(lines: ["  ", "12345"], known: []))
    }
}

final class PipelineTests: XCTestCase {
    final class Counting: SpeakerSource {
        let kind: SourceKind
        let answer: SpeakerVerdict?
        var asked = 0
        init(_ kind: SourceKind, _ answer: SpeakerVerdict?) { self.kind = kind; self.answer = answer }
        func verdict() -> SpeakerVerdict? { asked += 1; return answer }
    }

    let axSays = SpeakerVerdict(source: .accessibility, participants: ["A", "B"], speaking: ["A"])
    let screenSays = SpeakerVerdict(source: .screen, participants: ["A", "B"], speaking: ["B"])
    let on = SpeakerSettings(screenAnalysis: true, order: [.accessibility, .screen])

    func testAXFirstWhenItCanTell() {
        let ax = Counting(.accessibility, axSays), screen = Counting(.screen, screenSays)
        XCTAssertEqual(SpeakerPipeline(settings: on, sources: [ax, screen]).attribute(), .named(axSays))
        XCTAssertEqual(screen.asked, 0, "screen capture is not touched when AX answers")
    }

    func testScreenWhenAXCannotTell() {
        let ax = Counting(.accessibility, nil), screen = Counting(.screen, screenSays)
        XCTAssertEqual(SpeakerPipeline(settings: on, sources: [ax, screen]).attribute(), .named(screenSays))
    }

    func testScreenOffByDefaultFallsBackToMeOrOther() {
        let ax = Counting(.accessibility, nil), screen = Counting(.screen, screenSays)
        let p = SpeakerPipeline(settings: .default, sources: [ax, screen])
        XCTAssertEqual(p.active, [.accessibility])
        XCTAssertEqual(p.attribute(), .meOrOther)
        XCTAssertEqual(screen.asked, 0, "screen analysis never runs while it is off")
    }

    func testOrderComesFromSettings() {
        let ax = Counting(.accessibility, axSays), screen = Counting(.screen, screenSays)
        let p = SpeakerPipeline(settings: SpeakerSettings(screenAnalysis: true, order: [.screen, .accessibility]), sources: [ax, screen])
        XCTAssertEqual(p.attribute(), .named(screenSays))
    }

    /// The AX source answers only when the tree carries a speaking marker.
    func testAXSourceStepsAsideWithoutAMarker() {
        let noMarker = TreeNode(role: .document, children: [
            TreeNode(role: .group, children: [TreeNode(role: .button, name: "More options for A")]),
            TreeNode(role: .group, children: [TreeNode(role: .button, name: "More options for B")]),
        ])
        XCTAssertNil(AXSpeakerSource { noMarker }.verdict())

        let silentIndicators = TreeNode(role: .document, children: ["A", "B"].map { n in
            TreeNode(role: .group, children: [
                TreeNode(role: .group, classes: ["IisKdb", "gjg47c"]),
                TreeNode(role: .button, name: "More options for \(n)"),
            ])
        })
        XCTAssertEqual(AXSpeakerSource { silentIndicators }.verdict(),
                       SpeakerVerdict(source: .accessibility, participants: ["A", "B"], speaking: []))
    }

    /// Exactly one lit tile gives a name; none, or an overlap, gives unknown (after Vexa's pickBoundName).
    func testBindsANameOnlyWhenExactlyOneTileIsLit() {
        XCTAssertEqual(BoundSpeaker.bind(lit: []), .unknown)
        XCTAssertEqual(BoundSpeaker.bind(lit: ["A"]), .named("A"))
        XCTAssertEqual(BoundSpeaker.bind(lit: ["A", "B"]), .unknown)
        XCTAssertEqual(BoundSpeaker.bind(lit: ["A", "B", "C"]), .unknown)

        let lit = { (names: [String]) in Counting(.accessibility, SpeakerVerdict(source: .accessibility, participants: ["A", "B"], speaking: names)) }
        XCTAssertEqual(SpeakerPipeline(settings: .default, sources: [lit(["A"])]).attribute().name, "A")
        XCTAssertNil(SpeakerPipeline(settings: .default, sources: [lit([])]).attribute().name)
        XCTAssertNil(SpeakerPipeline(settings: .default, sources: [lit(["A", "B"])]).attribute().name)
        XCTAssertNil(SpeakerPipeline(settings: .default, sources: [Counting(.accessibility, nil)]).attribute().name,
                     "me/other fallback carries no name")
    }
}
