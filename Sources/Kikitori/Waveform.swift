import SwiftUI

/// Maps a peak amplitude to 0...1 on a -60...0 dBFS scale.
func meterLevel(_ peak: Float) -> Double {
    guard peak > 0 else { return 0 }
    return Double(min(max((20 * log10(peak) + 60) / 60, 0), 1))
}

/// Eases a jumpy meter reading: rises fast, falls slowly. Starts at the first reading.
final class LevelSmoother {
    private var value: Double?

    func next(_ target: Double) -> Double {
        guard let value else { self.value = target; return target }
        let eased = value + (target - value) * (target > value ? 0.45 : 0.1)
        self.value = eased
        return eased
    }
}

/// A row of thin rounded bars, tallest in the middle and dots at the ends, moving with
/// `level` (0...1, read once per frame). Redraws at most 20 times a second. With reduced motion
/// on, the bars stop swaying and only their height follows the level, twice a second.
struct Waveform: View {
    var level: () -> Double
    var color: Color
    var bars = 15
    @State private var smoother = LevelSmoother()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.5 : 1 / 20)) { context in
            let level = smoother.next(level())
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas { gc, size in
                let pitch = size.width / Double(bars)
                let width = min(pitch * 0.55, 4)
                for i in 0..<bars {
                    let u = (Double(i) + 0.5) / Double(bars)
                    let envelope = pow(sin(.pi * u), 1.4)
                    let motion = reduceMotion ? 0.8 : 0.55 + 0.45 * sin(t * 7 + Double(i) * 0.9) * cos(t * 2.3 + Double(i) * 0.37)
                    let height = max(width, size.height * envelope * level * motion)
                    let rect = CGRect(x: pitch * Double(i) + (pitch - width) / 2, y: (size.height - height) / 2,
                                      width: width, height: height)
                    gc.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                            with: .color(color.opacity(0.4 + 0.6 * envelope)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
