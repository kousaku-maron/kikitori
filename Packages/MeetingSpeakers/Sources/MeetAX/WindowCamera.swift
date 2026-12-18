#if os(macOS)
import CoreMedia
import CoreVideo
import Foundation
import MeetModel
import os
import ScreenCaptureKit

/// Watches windows with ScreenCaptureKit, a few times a second and one pixel per point, and cuts
/// small discs out of the latest frame. That frame stays in memory until the next one, and nothing
/// but the discs leaves this class. Needs the screen recording permission.
public final class WindowCamera: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let framesPerSecond: CMTimeScale = 5
    /// Keeps watching this long after the last question, because starting takes a moment and people
    /// mute between sentences.
    static let lingers = 30.0
    static let retriesAfter = 5.0

    /// One window at one size.
    private final class Watch {
        let width: Int, height: Int
        var stream: SCStream?
        var frame: CVPixelBuffer?
        var lastAsked: Double
        var failedAt: Double?

        init(width: Int, height: Int, at time: Double) { (self.width, self.height, lastAsked) = (width, height, time) }
    }
    private struct State {
        /// Two calls, or a page and its small window, can be visible together. Moving one stream
        /// between them would restart it at every reading, which costs half a core.
        var watches: [CGWindowID: Watch] = [:]
        /// The user ended it from the menu bar.
        var refused = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let frames = DispatchQueue(label: "app.kikitori.window-camera", qos: .utility)

    /// What the window shows at each place, with black around the disc that fits in it. Empty until
    /// the first frame arrives. Places and `bounds` are in screen points.
    func pictures(of window: CGWindowID, bounds: Rect, at places: [String: Rect]) -> [String: Pixels] {
        let (width, height) = (Int(bounds.w.rounded()), Int(bounds.h.rounded()))
        guard width > 0, height > 0 else { return [:] }
        let now = ProcessInfo.processInfo.systemUptime
        let (frame, new, old) = state.withLockUnchecked { state -> (CVPixelBuffer?, Watch?, SCStream?) in
            guard !state.refused else { return (nil, nil, nil) }
            let watch = state.watches[window]
            watch?.lastAsked = now
            if let failedAt = watch?.failedAt {
                if now - failedAt < Self.retriesAfter { return (nil, nil, nil) }
            } else if let watch, watch.width == width, watch.height == height {
                return (watch.frame, nil, nil)
            }
            let new = Watch(width: width, height: height, at: now)
            state.watches[window] = new
            return (nil, new, watch?.stream)
        }
        old?.stopCapture()
        if let new { Task { await start(new, of: window) } }
        guard let frame else { return [:] }
        return places.compactMapValues { Self.disc(in: frame, x: $0.x - bounds.x, y: $0.y - bounds.y, w: $0.w, h: $0.h) }
    }

    /// Lets go of the windows that nobody asks about any more.
    func rest() {
        let now = ProcessInfo.processInfo.systemUptime
        stop { now - $0.lastAsked > Self.lingers }
    }

    func stop() { stop { _ in true } }

    private func stop(where isDone: (Watch) -> Bool) {
        let streams = state.withLockUnchecked { state in
            let done = state.watches.filter { isDone($0.value) }
            for window in done.keys { state.watches[window] = nil }
            return done.values.compactMap(\.stream)
        }
        for stream in streams { stream.stopCapture() }
    }

    private func start(_ watch: Watch, of id: CGWindowID) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { $0.windowID == id }) else { return ended(where: { $0 === watch }) }
            let configuration = SCStreamConfiguration()
            (configuration.width, configuration.height) = (watch.width, watch.height)
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
            // Stopped, or replaced by another size, in the meantime.
            guard state.withLockUnchecked({ state in
                guard state.watches[id] === watch else { return false }
                watch.stream = stream
                return true
            }) else { return }
            try await stream.startCapture()
            if state.withLockUnchecked({ $0.watches[id] !== watch }) { try? await stream.stopCapture() }
        } catch {
            ended(where: { $0 === watch })
        }
    }

    private func ended(byUser: Bool = false, where isIt: (Watch) -> Bool) {
        state.withLockUnchecked { state in
            guard let watch = state.watches.values.first(where: isIt) else { return }
            (watch.stream, watch.frame, watch.failedAt) = (nil, nil, ProcessInfo.processInfo.systemUptime)
            if byUser { state.refused = true }
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        ended(byUser: (error as? SCStreamError)?.code == .userStopped) { $0.stream === stream }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Without a change in the window there is no new image, and the last one still holds.
        guard type == .screen, let image = buffer.imageBuffer else { return }
        state.withLockUnchecked { state in state.watches.values.first { $0.stream === stream }?.frame = image }
    }

    private static func disc(in frame: CVPixelBuffer, x: Double, y: Double, w: Double, h: Double) -> Pixels? {
        let (left, top, width, height) = (Int(x.rounded()), Int(y.rounded()), Int(w.rounded()), Int(h.rounded()))
        guard width > 0, height > 0, width <= 100, height <= 100, left >= 0, top >= 0,
              left + width <= CVPixelBufferGetWidth(frame), top + height <= CVPixelBufferGetHeight(frame),
              CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(frame)
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width where Pixels.isInDisc(x: x, y: y, width: width, height: height) {
                let from = base + (top + y) * row + (left + x) * 4, to = (y * width + x) * 3
                (rgb[to], rgb[to + 1], rgb[to + 2]) = (from[2], from[1], from[0])
            }
        }
        return Pixels(width: width, height: height, rgb: rgb)
    }
}
#endif
