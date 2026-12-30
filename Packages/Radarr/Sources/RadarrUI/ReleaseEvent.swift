import Foundation
import RadarrAPI

struct ReleaseEvent: Identifiable, Sendable {
	enum Kind: Int, CaseIterable, Sendable {
		case cinema, digital, physical

		var label: String {
			switch self {
			case .cinema: "Cinema"
			case .digital: "Digital"
			case .physical: "Physical"
			}
		}
	}

	struct EventID: Hashable, Sendable {
		let movieID: Int
		let kind: Kind
	}

	var id: EventID { EventID(movieID: movie.id, kind: kind) }
	let movie: CalendarMovie
	let kind: Kind
	let day: Date

	static func expand(_ movies: [CalendarMovie], in range: Range<Date>, calendar: Calendar) -> [Self] {
		// These encode civil dates, not instants. Read the supplied Gregorian day in the viewer's zone.
		var local = Calendar(identifier: .gregorian)
		local.timeZone = calendar.timeZone
		let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
		var events: [Self] = []
		for movie in movies {
			let dates: [(Kind, String?)] = [
				(.cinema, movie.inCinemas), (.digital, movie.digitalRelease), (.physical, movie.physicalRelease),
			]
			for (kind, raw) in dates {
				guard let raw, !raw.hasPrefix("0001-") else { continue }
				let civil = String(raw.prefix(10))
				let parts = civil.split(separator: "-").compactMap { Int($0) }
				guard parts.count == 3,
					let date = local.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
					format.format(date) == civil, range.contains(date)
				else { continue }
				events.append(Self(movie: movie, kind: kind, day: calendar.startOfDay(for: date)))
			}
		}
		return events.sorted(by: precedes)
	}

	static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
		(lhs.day, lhs.movie.id, lhs.kind.rawValue) < (rhs.day, rhs.movie.id, rhs.kind.rawValue)
	}
}

struct ReleaseFilter: Equatable {
	enum Monitoring: String, CaseIterable {
		case all = "All Movies"
		case monitored = "Monitored"
		case unmonitored = "Unmonitored"
	}

	var monitoring = Monitoring.all
	var tags: Set<Int> = []
	var kinds = Set(ReleaseEvent.Kind.allCases)

	func includes(_ event: ReleaseEvent) -> Bool {
		kinds.contains(event.kind)
			&& (tags.isEmpty || !tags.isDisjoint(with: event.movie.tags ?? []))
			&& (monitoring == .all || event.movie.monitored == (monitoring == .monitored))
	}
}
