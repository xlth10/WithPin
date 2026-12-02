import XCTest
@testable import WithPinCore

final class NaturalTimeParserTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testRelativeReminderParsing() {
        let now = makeDate(2026, 12, 1, 14, 0)
        let parsed = NaturalTimeParser.parse("30分钟后关火", now: now, calendar: calendar)
        XCTAssertEqual(parsed.title, "关火")
        XCTAssertNil(parsed.due)
        XCTAssertEqual(parsed.remind, makeDate(2026, 12, 1, 14, 30))

        let half = NaturalTimeParser.parse("半小时后提醒我回电话", now: now, calendar: calendar)
        XCTAssertEqual(half.title, "回电话")
        XCTAssertEqual(half.remind, makeDate(2026, 12, 1, 14, 30))
    }

    func testAbsoluteAfternoonAndTomorrowParsing() {
        let now = makeDate(2026, 12, 1, 10, 0)
        let today = NaturalTimeParser.parse("下午3点半给小王发报价", now: now, calendar: calendar)
        XCTAssertEqual(today.title, "给小王发报价")
        XCTAssertEqual(today.remind, makeDate(2026, 12, 1, 15, 30))
        XCTAssertNil(today.due)

        let tomorrow = NaturalTimeParser.parse("明天上午10点 产品评审", now: now, calendar: calendar)
        XCTAssertEqual(tomorrow.title, "产品评审")
        XCTAssertEqual(tomorrow.remind, makeDate(2026, 12, 2, 10, 0))
    }

    func testDeadlineMarkerSetsDueInsteadOfRemind() {
        let now = makeDate(2026, 12, 1, 10, 0) // Tuesday
        let due = NaturalTimeParser.parse("周五下午5点前交方案", now: now, calendar: calendar)
        XCTAssertEqual(due.title, "交方案")
        XCTAssertEqual(due.due, makeDate(2026, 12, 4, 17, 0))
        XCTAssertNil(due.remind)
    }

    func testPlainSentenceDoesNotFalseTrigger() {
        let now = makeDate(2026, 12, 1, 10, 0)
        let plain = NaturalTimeParser.parse("整理一点想法", now: now, calendar: calendar)
        XCTAssertEqual(plain.title, "整理一点想法")
        XCTAssertNil(plain.due)
        XCTAssertNil(plain.remind)
    }
}
