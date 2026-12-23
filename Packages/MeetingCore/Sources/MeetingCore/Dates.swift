import Foundation

/// e.g. 「12月18日（金） 10:15 の会議」.
func meetingTitle(_ startedAt: Date) -> String { "\(japanese("M月d日（E） H:mm", startedAt)) の会議" }

/// e.g. 「2026年12月18日 金曜日 10:15」.
public func meetingDate(_ date: Date) -> String { japanese("y年M月d日 EEEE H:mm", date) }

public func meetingTime(_ date: Date) -> String { japanese("H:mm", date) }

/// e.g. 「42分」「1時間5分」.
public func durationLabel(_ seconds: TimeInterval) -> String {
    let minutes = Int(seconds / 60)
    return minutes < 1 ? "1分未満" : minutes < 60 ? "\(minutes)分" : "\(minutes / 60)時間\(minutes % 60)分"
}

private func japanese(_ format: String, _ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.dateFormat = format
    return formatter.string(from: date)
}

/// The heading of a day in the list: 「今日」 with 「12月18日 金曜日」, 「昨日」, 「12月15日」 with
/// 「火曜日」, or with the year when it is another one.
public struct DayHeading: Equatable {
    public let title: String
    public let detail: String

    public init(_ day: Date, today: Date, calendar: Calendar = .current) {
        let sameYear = calendar.isDate(day, equalTo: today, toGranularity: .year)
        let date = japanese(sameYear ? "M月d日" : "y年M月d日", day)
        let weekday = japanese("EEEE", day)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: today)).day
        switch days {
        case 0: (title, detail) = ("今日", "\(date) \(weekday)")
        case 1: (title, detail) = ("昨日", "\(date) \(weekday)")
        default: (title, detail) = (date, weekday)
        }
    }
}
