import Foundation
import SonarrAPI
import Testing
import UniformTypeIdentifiers

@testable import SonarrUI

private func sample(_ id: Int, _ date: String, timed: Bool = true, season: Int = 1) throws -> Airing {
	let json = """
		{"id":\(id),"series":{"id":1,"title":"Sky","monitored":true},
		"seasonNumber":\(season),"episodeNumber":1,"monitored":true,"hasFile":false,"runtime":45,
		"\(timed ? "airDateUtc":"airDate")":"\(date)"}
		"""
	return try JSONDecoder().decode(Airing.self, from: Data(json.utf8))
}
@Test func dstWindowsAndFirstWeekday() throws {
	var calendar = Calendar(identifier: .gregorian)
	calendar.timeZone = try #require(TimeZone(identifier: "Europe/Amsterdam"))
	calendar.firstWeekday = 2
	let sunday = try Date("2026-03-29T12:00:00Z", strategy: .iso8601)
	let week = ScheduleMode.week.window(for: sunday, calendar: calendar)
	#expect(calendar.component(.weekday, from: week.lowerBound) == 2)
	#expect(week.upperBound.timeIntervalSince(week.lowerBound) == 167 * 3600)
	let agenda = ScheduleMode.agenda.window(for: sunday, calendar: calendar)
	#expect(calendar.dateComponents([.day], from: agenda.lowerBound, to: agenda.upperBound).day == 14)
}
@Test func dateOnlyMidnightAndMovedEpisodeAcrossPages() throws {
	var calendar = Calendar(identifier: .gregorian)
	calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
	let start = try Date("2026-03-01T08:00:00Z", strategy: .iso8601)
	let page = ScheduleMode.agenda.window(for: start, calendar: calendar)
	let second = ScheduleMode.agenda.window(for: page.upperBound, calendar: calendar)
	let midnight = try sample(1, "2026-03-10T00:00:00Z")
	let dateOnly = try sample(2, "2026-03-10", timed: false, season: 0)
	#expect(midnight.premiere && !dateOnly.premiere)
	var index = ScheduleIndex()
	index.replace(page, with: [midnight, dateOnly, midnight], calendar: calendar)
	#expect(index.items.count == 2)
	let first = try #require(index.items[1])
	let special = try #require(index.items[2])
	#expect(calendar.component(.day, from: first.date) == 9)
	#expect(calendar.component(.day, from: special.date) == 10)
	let moved = try sample(1, "2026-03-16T19:00:00Z")
	index.replace(second, with: [moved], calendar: calendar)
	index.replace(page, with: [dateOnly], calendar: calendar)
	#expect(index.items.count == 2)
	let result = try #require(index.items[1])
	#expect(calendar.component(.day, from: result.date) == 16)
	let episodes = index.days(in: calendar).values.joined()
	let occurrences = episodes.count { $0.id == moved.id }
	#expect(occurrences == 1)
}
@MainActor @Test func calendarSettingsArePerInstallation() throws {
	let suite = UUID().uuidString
	let defaults = try #require(UserDefaults(suiteName: suite))
	defer { defaults.removePersistentDomain(forName: suite) }
	let client = try Client(address: "https://example.invalid", key: { UUID().uuidString })
	let id = UUID()
	let model = Schedule(id: id, client: client, defaults: defaults)
	model.settings.mode = .month
	model.settings.filter.tags = [2, 3]
	model.settings.filter.unmonitored = true
	let other = Schedule(id: UUID(), client: client, defaults: defaults)
	#expect(other.settings.mode == .agenda)
	#expect(other.settings.filter == ScheduleFilter())
	let restored = Schedule(id: id, client: client, defaults: defaults)
	#expect(restored.settings == model.settings)
}

@MainActor @Test func exportDocumentContainsOnlySnapshotBytes() throws {
	let snapshot = Data("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n".utf8)
	let document = ScheduleDocument(data: snapshot)
	#expect(document.data == snapshot)
	#expect(ScheduleDocument.readableContentTypes.first?.preferredFilenameExtension == "ics")
}

@MainActor @Test func failedFilterChangeNeverMixesSchedules() async throws {
	let now = Date(timeIntervalSince1970: 0)
	let client = try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			if url.query?.contains("unmonitored=true") == true { throw Failure.offline }
			let json = """
				[{"id":1,"series":{"id":7,"title":"Sky","monitored":true},"seasonNumber":1,
				"episodeNumber":1,"monitored":true,"hasFile":false,"runtime":45,"airDateUtc":"1970-01-02T10:00:00Z"}]
				"""
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(json.utf8), response)
		})
	let suite = UUID().uuidString
	let defaults = try #require(UserDefaults(suiteName: suite))
	defer { defaults.removePersistentDomain(forName: suite) }
	let model = Schedule(id: UUID(), client: client, defaults: defaults, now: now)
	let first = model.query(.current)
	await model.load(first)
	#expect(model.index.items.count == 1)
	model.settings.filter.unmonitored = true
	await model.load(model.query(.current))
	await model.load(first)
	#expect(model.index.items.isEmpty && model.problem != nil)
}

@Test func currentEpisodeIsOnAirUntilItsEnd() throws {
	let row = try sample(42, "2026-03-10T00:00:00Z")
	let start = try #require(row.episode.airtime)
	#expect(!row.onAir(at: start.addingTimeInterval(-1)))
	#expect(row.onAir(at: start.addingTimeInterval(60)))
	#expect(!row.onAir(at: start.addingTimeInterval(45 * 60)))
}
