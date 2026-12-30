import Foundation

public struct CalendarMovie: Identifiable, Decodable, Sendable {
	public let id: Int
	public let title: String?
	public let monitored: Bool?
	public let tags: [Int]?
	public let inCinemas, digitalRelease, physicalRelease: String?
}

public struct CalendarTag: Identifiable, Decodable, Sendable {
	public let id: Int
	public let label: String?
}

extension RadarrClient {
	/// Radarr compares inclusive timestamps but returns whole movies. Ask for the next midnight
	/// and let the agenda clip each release to the half-open civil range. Keep tag labels off URLs.
	public func calendar(_ range: Range<Date>, timeZone: TimeZone) async throws -> [CalendarMovie] {
		guard !range.isEmpty else { throw RadarrError.invalidURL }
		let day = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
		let movies: [CalendarMovie] = try await get("calendar", query: [
			URLQueryItem(name: "start", value: day.format(range.lowerBound) + "T00:00:00Z"),
			URLQueryItem(name: "end", value: day.format(range.upperBound) + "T00:00:00Z"),
			URLQueryItem(name: "unmonitored", value: "true"),
		])
		return try validated(movies)
	}

	public func calendarTags() async throws -> [CalendarTag] {
		let tags: [CalendarTag] = try await get("tag")
		return try validated(tags)
	}

	private func validated<Row: Identifiable>(_ rows: [Row]) throws -> [Row] where Row.ID == Int {
		var ids = Set<Int>()
		for row in rows {
			guard row.id > 0, Int32(exactly: row.id) != nil, ids.insert(row.id).inserted else {
				throw RadarrError.invalidResponse
			}
		}
		return rows
	}
}
