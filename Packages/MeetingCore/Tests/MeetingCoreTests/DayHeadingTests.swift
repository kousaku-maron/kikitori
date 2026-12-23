import XCTest
@testable import MeetingCore

final class DayHeadingTests: XCTestCase {
    private func day(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testRecentDaysHaveWordsAndOtherYearsHaveTheYear() {
        let today = day(2027, 1, 1, 0)
        XCTAssertEqual(DayHeading(day(2027, 1, 1, 23), today: today).title, "今日")
        XCTAssertEqual(DayHeading(day(2026, 12, 31, 9), today: today).title, "昨日")
        XCTAssertEqual(DayHeading(day(2026, 12, 31, 9), today: today).detail, "2026年12月31日 木曜日")
        XCTAssertEqual(DayHeading(day(2026, 12, 15, 9), today: today).title, "2026年12月15日")
        let older = DayHeading(day(2026, 12, 15, 9), today: day(2026, 12, 18, 1))
        XCTAssertEqual(older.title, "12月15日")
        XCTAssertEqual(older.detail, "火曜日")
    }
}
