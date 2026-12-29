import Foundation
import SonarrAPI
import SwiftUI

enum ScheduleMode: String, Codable, CaseIterable {
	case agenda = "Up Next"
	case week = "Week"
	case month = "Month"

	func window(for date: Date, calendar: Calendar) -> Range<Date> {
		let start = calendar.startOfDay(for: date)
		if self != .agenda, let period = calendar.dateInterval(of: self == .week ? .weekOfYear : .month, for: start) {
			return period.start..<period.end
		}
		return start..<(calendar.date(byAdding: .day, value: 14, to: start) ?? start)
	}
}

struct ScheduleSettings: Codable, Equatable {
	var mode = ScheduleMode.agenda
	var filter = ScheduleFilter()
	static func key(_ id: UUID) -> String { "Sonarr.calendar.\(id)" }
}

struct ScheduledEpisode: Identifiable {
	let airing: Airing
	let date: Date
	var id: Int { airing.id }
	init?(_ airing: Airing, calendar: Calendar) {
		self.airing = airing
		if let time = airing.episode.airtime { date = time; return }
		// A date without a time belongs to that civil day, not midnight UTC.
		guard let raw = airing.episode.airDate else { return nil }
		let parts = raw.split(separator: "-").compactMap { Int($0) }
		var gregorian = Calendar(identifier: .gregorian)
		gregorian.timeZone = calendar.timeZone
		guard parts.count == 3,
			let local = gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
		else { return nil }
		date = local
	}
}

struct ScheduleIndex {
	private(set) var items: [Int: ScheduledEpisode] = [:]
	mutating func replace(_ range: Range<Date>, with rows: [Airing], calendar: Calendar) {
		items = items.filter { !range.contains($0.value.date) }
		for row in rows {
			guard let item = ScheduledEpisode(row, calendar: calendar), range.contains(item.date) else { continue }
			items[item.id] = item
		}
	}
	func days(in calendar: Calendar) -> [Date: [ScheduledEpisode]] {
		let rows = items.values.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
		return Dictionary(grouping: rows) { calendar.startOfDay(for: $0.date) }
	}
}

@Observable @MainActor final class Schedule {
	let client: Client
	private let defaults: UserDefaults
	private let key: String
	var settings: ScheduleSettings {
		didSet { defaults.set(try? JSONEncoder().encode(settings), forKey: key) }
	}
	var selected: Date
	var anchor: Date
	private(set) var index = ScheduleIndex()
	private(set) var end: Date?
	private(set) var problem: Problem?
	private(set) var busy = false
	private(set) var tags: [Named] = []
	var tagsFailed = false
	private var request: UUID?
	private var loaded: Query?
	struct Query: Equatable {
		let calendar: Calendar
		let range: Range<Date>
		let settings: ScheduleSettings
	}
	init(id: UUID, client: Client, defaults: UserDefaults = .standard, now: Date = .now) {
		self.client = client
		self.defaults = defaults
		key = ScheduleSettings.key(id)
		settings =
			defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ScheduleSettings.self, from: $0) }
			?? ScheduleSettings()
		selected = now
		anchor = now
	}
	func query(_ calendar: Calendar) -> Query {
		Query(calendar: calendar, range: settings.mode.window(for: anchor, calendar: calendar), settings: settings)
	}
	func jump(_ date: Date) {
		selected = date
		anchor = date
	}
	func loadTags() async {
		do {
			let result = try await client.tags()
			try Task.checkCancellation()
			tags = result
			tagsFailed = false
		} catch { if !Task.isCancelled { tagsFailed = true } }
	}
	func load(_ query: Query, more: Bool = false) async {
		guard query == self.query(query.calendar) else { return }
		let calendar = query.calendar
		let token = UUID()
		request = token
		if loaded != query {
			index = ScheduleIndex()
			end = nil
			loaded = query
		}
		busy = true
		problem = nil
		defer { if request == token { busy = false } }
		let start = more ? end ?? query.range.lowerBound : query.range.lowerBound
		let finish =
			more
			? (calendar.date(byAdding: .day, value: 14, to: start) ?? query.range.upperBound)
			: end ?? query.range.upperBound
		var cursor = start
		var snapshot = index
		do {
			while cursor < finish {
				let next = min(finish, calendar.date(byAdding: .day, value: 31, to: cursor) ?? finish)
				let rows = try await client.airings(in: cursor..<next, filter: query.settings.filter)
				try Task.checkCancellation()
				guard request == token, query == self.query(calendar) else { return }
				snapshot.replace(cursor..<next, with: rows, calendar: calendar)
				cursor = next
			}
			index = snapshot
			end = finish
		} catch {
			guard request == token, !Task.isCancelled, !(error is CancellationError) else { return }
			problem = Problem(error)
		}
	}
}
