import Foundation

/// How long a meeting keeps its audio once it is transcribed. The raw value is what the settings store.
public enum AudioRetention: String, CaseIterable, Identifiable {
    case forever, untilTranscribed, week, month

    public static let key = "audioRetention"
    public static var current: AudioRetention {
        UserDefaults.standard.string(forKey: key).flatMap(AudioRetention.init) ?? .forever
    }

    public var id: Self { self }

    public var name: String {
        switch self {
        case .forever: "しない"
        case .untilTranscribed: "清書が終わったらすぐ"
        case .week: "7日後"
        case .month: "30日後"
        }
    }

    /// Audio of meetings transcribed by then goes. nil deletes nothing.
    public func cutoff(now: Date) -> Date? {
        switch self {
        case .forever: nil
        case .untilTranscribed: now
        case .week: now.addingTimeInterval(-7 * 86_400)
        case .month: now.addingTimeInterval(-30 * 86_400)
        }
    }
}
