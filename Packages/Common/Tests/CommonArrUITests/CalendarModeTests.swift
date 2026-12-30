import CommonArrUI
import Foundation
import Testing

@Test func calendarLabelsFollowTheSuppliedZoneAcrossNewYear() throws {
	var calendar = Calendar(identifier: .gregorian)
	calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
	let midnight = try Date("2025-12-31T10:00:00Z", strategy: .iso8601)
	let labels = CalendarDayLabels(calendar: calendar, locale: Locale(identifier: "en_US"))
	#expect(labels.month(midnight) == "January 2026")
	#expect(labels.day(midnight) == "1")
	#expect(labels.accessibility(midnight) == "Thursday, January 1, 2026")
	#expect(labels.section(midnight) == "Thursday, Jan 1")
	#expect(labels.abbreviated(midnight) == "Jan 1, 2026")
	calendar.timeZone = .gmt
	let utc = CalendarDayLabels(calendar: calendar, locale: Locale(identifier: "en_US"))
	#expect(utc.month(midnight) == "December 2025")
	#expect(utc.day(midnight) == "31")
	#expect(utc.section(midnight) == "Wednesday, Dec 31")
}

@Test func dstWindowsAndFirstWeekday() throws {
	var calendar = Calendar(identifier: .gregorian)
	calendar.timeZone = try #require(TimeZone(identifier: "Europe/Amsterdam"))
	calendar.firstWeekday = 2
	let sunday = try Date("2026-03-29T12:00:00Z", strategy: .iso8601)
	let week = CalendarMode.week.window(for: sunday, calendar: calendar)
	#expect(calendar.component(.weekday, from: week.lowerBound) == 2)
	#expect(week.upperBound.timeIntervalSince(week.lowerBound) == 167 * 3600)
	let agenda = CalendarMode.agenda.window(for: sunday, calendar: calendar)
	#expect(calendar.dateComponents([.day], from: agenda.lowerBound, to: agenda.upperBound).day == 14)
	let month = CalendarMode.month.window(for: sunday, calendar: calendar)
	#expect(calendar.dateComponents([.day], from: month.lowerBound, to: month.upperBound).day == 31)
}

@Test func agendaEndsAtMidnightEvenWhenItsFirstDayStartsAtOne() throws {
	var calendar = Calendar(identifier: .gregorian)
	calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
	let date = try Date("2018-11-04T12:00:00Z", strategy: .iso8601)
	let window = CalendarMode.agenda.window(for: date, calendar: calendar)
	#expect(calendar.component(.hour, from: window.lowerBound) == 1)
	#expect(calendar.component(.day, from: window.upperBound) == 18)
	#expect(calendar.component(.hour, from: window.upperBound) == 0)
}
