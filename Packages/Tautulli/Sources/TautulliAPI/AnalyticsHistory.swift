import Foundation

extension AnalyticsRank {
	public func history(card: AnalyticsCard, library: String, days: Int) -> AnalyticsHistory {
		var scope = AnalyticsHistory(days: days)
		switch card {
		case .users:
			scope.query.user = userID ?? ""
			scope.unsupported = userID == nil
		case .platforms:
			scope.unsupported = true
		case .movies, .popularMovies:
			scope.query = HistoryQuery(ratingKey: key)
			scope.unsupported = key == nil
		case .television, .popularTV, .music, .popularMusic:
			if live {
				scope.query = HistoryQuery(ratingKey: key)
				scope.unsupported = key == nil
			} else {
				scope.parent = parent ?? key
				scope.unsupported = scope.parent == nil
			}
		}
		scope.query.library = library
		return scope
	}
}

public struct AnalyticsHistory: Sendable {
	public fileprivate(set) var query = HistoryQuery()
	public fileprivate(set) var parent: String?
	public fileprivate(set) var unsupported = false
	public private(set) var peak = false
	private var weekday: String?
	private var days: Int?

	fileprivate init(days: Int) { self.days = days }

	public init(graph: AnalyticsGraph, point: AnalyticsPoint, days: Int) {
		self.days = days
		peak = graph == .concurrency
		switch graph {
		case .dates, .concurrency, .decisions:
			if Self.date(point.category, format: "yyyy-MM-dd") != nil {
				query.day = point.category
				self.days = nil
			} else {
				unsupported = true
			}
		case .months:
			if let date = Self.date(point.category, format: "MMM yyyy") {
				query.day = Self.monthDays(date).joined(separator: ",")
				self.days = nil
			} else {
				unsupported = true
				self.days = nil
			}
		case .weekdays: weekday = point.category
		default: unsupported = true
		}
		switch point.series {
		case "Movies": query.media = "movie"
		case "TV": query.media = "episode"
		case "Music": query.media = "track"
		case "Live TV": query.media = "live"
		case "Direct Play": query.decision = "direct play"
		case "Direct Stream": query.decision = "copy"
		case "Transcode": query.decision = "transcode"
		case "Max. Concurrent Streams", "Total": break
		default: unsupported = true
		}
	}

	// Parse calendar labels, not instants in the phone's time zone. DST must not shift a bucket.
	private static func formatter(_ format: String) -> DateFormatter {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.calendar = Calendar(identifier: .gregorian)
		formatter.timeZone = TimeZone(secondsFromGMT: 0)
		formatter.dateFormat = format
		return formatter
	}

	private static func date(_ label: String, format: String) -> Date? {
		let parser = formatter(format)
		guard let date = parser.date(from: label), parser.string(from: date) == label else { return nil }
		return date
	}

	private static func monthDays(_ date: Date) -> [String] {
		let parser = formatter("yyyy-MM-dd")
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = parser.timeZone
		guard let range = calendar.range(of: .day, in: .month, for: date) else { return [] }
		return range.compactMap { day in
			calendar.date(byAdding: .day, value: day - 1, to: date).map { parser.string(from: $0) }
		}
	}

	// Freeze server calendar dates once for all pages. Never guess the server's local day from Date.now.
	public func resolved(client: TautulliClient) async throws -> Self {
		guard let days else {
			guard !query.day.isEmpty else { throw TautulliError.malformed }
			return self
		}
		let dates = try await client.analyticsGraph(.dates, days: days).labels
		let parser = Self.formatter("yyyy-MM-dd")
		let names = Self.formatter("EEEE")
		let selected = dates.filter { label in
			guard let date = parser.date(from: label), parser.string(from: date) == label else { return false }
			return weekday == nil || names.string(from: date) == weekday
		}
		guard !selected.isEmpty else { throw TautulliError.malformed }
		var result = self
		result.query.day = selected.joined(separator: ",")
		result.days = nil
		return result
	}
}

extension TautulliClient {
	public func analyticsHistory(_ scope: AnalyticsHistory, start: Int) async throws -> HistoryPage {
		guard !scope.query.day.isEmpty else { throw TautulliError.malformed }
		if scope.parent == nil { return try await history(scope.query, start: start) }
		var parameters = scope.query.parameters(start: start)
		parameters["grandparent_rating_key"] = scope.parent
		return try await request("get_history", parameters: parameters)
	}
}
