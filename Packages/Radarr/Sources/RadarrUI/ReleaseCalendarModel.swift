import CommonArrUI
import Foundation
import Observation
import RadarrAPI

extension ReleaseCalendar {
	struct Query: Equatable {
		let calendar: Calendar
		let mode: CalendarMode
		let range: Range<Date>
	}

	@MainActor @Observable final class Model {
		let session: RadarrSession
		private let generation: UUID
		private var request: UUID?
		private var loaded: Query?
		private var snapshot: [ReleaseEvent]?
		private(set) var end: Date?
		private enum Failure { case refresh, page }
		private var failure: Failure?
		var failed: Bool { failure != nil }
		var retryPage: Bool { failure == .page }
		private(set) var tags: [CalendarTag] = []
		private(set) var tagsFailed = false
		var problem: ConnectionForm.Model.Problem?
		var selectedMovie: Int?
		var selected: Date
		var mode = CalendarMode.agenda
		var filter = ReleaseFilter()
		var busy: Bool { request != nil }
		var events: [ReleaseEvent]? { generation == session.generation ? snapshot : nil }

		init(session: RadarrSession, now: Date) {
			self.session = session
			generation = session.generation
			selected = now
		}

		func query(_ calendar: Calendar) -> Query {
			Query(calendar: calendar, mode: mode, range: mode.window(for: selected, calendar: calendar))
		}

		func visible(_ query: Query) -> [ReleaseEvent]? {
			guard loaded == query else { return nil }
			return events?.filter(filter.includes)
		}

		func exportRows(_ query: Query) -> [ReleaseEvent]? {
			guard !failed, !busy, query == self.query(query.calendar),
				let rows = visible(query), !rows.isEmpty
			else { return nil }
			return rows
		}

		func open(_ event: ReleaseEvent) {
			guard events?.contains(where: { $0.id == event.id }) == true else { return }
			selectedMovie = event.movie.id
		}

		func loadTags() async {
			guard generation == session.generation else { return }
			do {
				let result = try await session.withClient { try await $0.calendarTags() }
				guard !Task.isCancelled, generation == session.generation else { return }
				tags = result.sorted { ($0.label ?? "") < ($1.label ?? "") }
				tagsFailed = false
			} catch {
				if !Task.isCancelled, generation == session.generation { tagsFailed = true }
			}
		}

		func load(_ query: Query, more: Bool = false) async {
			guard !Task.isCancelled, generation == session.generation, query == self.query(query.calendar) else { return }
			let token = UUID()
			request = token
			defer { if request == token { request = nil } }
			if loaded != query {
				loaded = query
				snapshot = nil
				end = nil
				failure = nil
				problem = nil
			}
			let calendar = query.calendar
			let lower = query.range.lowerBound
			let append = more && mode == .agenda && end != nil
			let start = append ? end ?? lower : lower
			let finish = append ? mode.window(for: start, calendar: calendar).upperBound : end ?? query.range.upperBound
			do {
				let movies = try await session.withClient { client in
					try await client.calendar(start..<finish, timeZone: calendar.timeZone)
				}
				guard request == token, generation == session.generation, !Task.isCancelled,
					query == self.query(calendar)
				else { return }
				// Every returned movie contains all three dates. Replace its earlier events too if a date moved.
				let updated = Set(movies.map(\.id))
				let retained = append ? (snapshot ?? []).filter { !updated.contains($0.movie.id) } : []
				let rows = ReleaseEvent.expand(movies, in: lower..<finish, calendar: calendar)
				snapshot = retained.isEmpty ? rows : (retained + rows).sorted(by: ReleaseEvent.precedes)
				end = finish
				// A page cannot validate earlier days retained after a failed refresh.
				if !append || failure == .page { failure = nil }
				problem = nil
			} catch {
				guard request == token, generation == session.generation, !Task.isCancelled,
					query == self.query(calendar)
				else { return }
				if failure != .refresh { failure = append ? .page : .refresh }
				problem = (error as? RadarrError) == .http(404) ? .unsupported : ConnectionForm.Model.Problem(error)
			}
		}
	}
}
