import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite(.tags(.radarrCalendar)) struct ReleaseCalendarTests {
	private func events(_ zone: String) throws -> [ReleaseEvent] {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = try #require(TimeZone(identifier: zone))
		let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
		let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 2)))
		let json = #"""
			[{"id":9,"title":"Harbor","monitored":true,"tags":[7],"inCinemas":"2026-03-08T00:00:00Z",
			"digitalRelease":"2026-03-08T23:59:59-08:00","physicalRelease":"2026-11-02T00:00:00Z"},
			{"id":2,"title":"Drift","monitored":false,"tags":[8],"physicalRelease":"2026-11-01",
			"digitalRelease":"2026-03-07T23:59:59Z","inCinemas":null},
			{"id":3,"inCinemas":"0001-01-01","physicalRelease":"2026-04-31","digitalRelease":"unknown"},{"id":4}]
			"""#
		let movies = try JSONDecoder().decode([CalendarMovie].self, from: Data(json.utf8))
		return ReleaseEvent.expand(movies, in: start..<end, calendar: calendar)
	}

	@Test(arguments: ["America/Los_Angeles", "Pacific/Kiritimati", "Europe/Amsterdam", "UTC"])
	func simultaneousMidnightAndDST(_ zone: String) throws {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = try #require(TimeZone(identifier: zone))
		let rows = try events(zone)
		#expect(rows.map(\.kind) == [.cinema, .digital, .physical])
		#expect(Set(rows.map(\.id)).count == 3)
		#expect(rows.map(\.movie.id) == [9, 9, 2])
		#expect(rows.map { calendar.component(.day, from: $0.day) } == [8, 8, 1])
		#expect(rows.allSatisfy { calendar.startOfDay(for: $0.day) == $0.day })
	}

	@Test func privateSnapshotHasNoServerFieldsOrTitlesByDefault() throws {
		let zone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
		let rows = try events(zone.identifier)
		let now = try Date("2026-03-08T01:02:03Z", strategy: .iso8601)
		let data = ReleaseICS.snapshot(rows, timeZone: zone, now: now)
		let text = try #require(String(data: data, encoding: .utf8))
		let lines = text.components(separatedBy: "\r\n")
		#expect(text.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
		#expect(text.hasSuffix("END:VCALENDAR\r\n"))
		#expect(Set(lines.filter { $0.hasPrefix("UID:") }).count == 3)
		#expect(lines.filter { $0 == "CLASS:PRIVATE" }.count == 3)
		#expect(lines.contains("DTSTAMP:20260308T010203Z"))
		#expect(lines.filter { $0 == "DTSTART;VALUE=DATE:20260308" }.count == 2)
		#expect(lines.contains("DTSTART;VALUE=DATE:20261101"))
		#expect(!text.contains("Harbor"))
		#expect(!text.contains("URL:"))
	}

	@Test func titleOptInEscapesFoldsAndRejectsInjectedProperties() throws {
		let title = "North, West; " + String(repeating: "🎬", count: 40)
		let json = #"""
			[{"id":1,"title":"\#(title)","inCinemas":"2026-03-08","path":"/secret"},
			{"id":2,"title":"B\r\nURL:https://host.invalid/?apikey=private","digitalRelease":"2026-03-08"}]
			"""#
		let movies = try JSONDecoder().decode([CalendarMovie].self, from: Data(json.utf8))
		let now = try Date("2026-03-08T00:00:00Z", strategy: .iso8601)
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let rows = ReleaseEvent.expand(movies, in: now..<now.addingTimeInterval(86400), calendar: calendar)
		let data = ReleaseICS.snapshot(rows, timeZone: .gmt, now: now, includeTitles: true)
		let text = try #require(String(data: data, encoding: .utf8))
		#expect(text.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
		let unfolded = text.replacingOccurrences(of: "\r\n ", with: "")
		#expect(unfolded.contains("North\\, West\\; " + String(repeating: "🎬", count: 40)))
		#expect(!text.contains("host.invalid"))
		#expect(!text.contains("apikey"))
		#expect(!text.contains("/secret"))
	}

	@Test func filtersCombineWithAnyMatchingTag() throws {
		let rows = try events("UTC")
		var filter = ReleaseFilter()
		filter.tags = [5, 7]
		filter.kinds = [.cinema, .physical]
		#expect(rows.filter(filter.includes).map(\.kind) == [.cinema])
		filter.monitoring = .unmonitored
		#expect(rows.filter(filter.includes).isEmpty)
		filter.tags.insert(8)
		#expect(rows.filter(filter.includes).map(\.kind) == [.physical])
		filter.monitoring = .monitored
		#expect(rows.filter(filter.includes).map(\.kind) == [.cinema])
	}
}
