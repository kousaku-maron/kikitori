#if canImport(ScreenCaptureKit) && canImport(Vision)
import CoreGraphics
import Foundation
import MeetModel
import ScreenCaptureKit
import Vision

/// Grabs one frame of a window with ScreenCaptureKit. Needs the Screen Recording permission.
/// Call it a few times a second; it does not keep a stream open.
public final class WindowCapture: @unchecked Sendable {
    private let windowID: CGWindowID

    public init(windowID: CGWindowID) { self.windowID = windowID }

    public func frame() async throws -> CapturedFrame? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        config.capturesAudio = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let rgba = RGBAImage(image) else { return nil }
        let f = window.frame
        return CapturedFrame(image: rgba, window: Rect(x: f.minX, y: f.minY, w: f.width, h: f.height))
    }
}

extension RGBAImage {
    /// Draws a CGImage into an RGBA buffer.
    public init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, pixels: pixels)
    }

    public func cgImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// Reads the name drawn on a tile with Vision's text recognition (Japanese and English). No LLM.
public struct VisionTextRecognizer: TextRecognizer {
    public init() {}

    public func lines(in image: RGBAImage, region: Rect) -> [String] {
        guard let cg = image.cgImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = false
        // Vision's region is normalized with a bottom-left origin.
        let w = Double(image.width), h = Double(image.height)
        request.regionOfInterest = CGRect(x: region.x / w, y: 1 - (region.y + region.h) / h,
                                          width: region.w / w, height: region.h / h)
        try? VNImageRequestHandler(cgImage: cg).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}
#endif
