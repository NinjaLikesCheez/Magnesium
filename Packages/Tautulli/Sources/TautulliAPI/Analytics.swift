import Foundation

public enum AnalyticsCard: String, CaseIterable, Sendable {
	case movies = "top_movies"
	case television = "top_tv"
	case music = "top_music"
	case popularMovies = "popular_movies"
	case popularTV = "popular_tv"
	case popularMusic = "popular_music"
	case users = "top_users"
	case platforms = "top_platforms"

	public var popularity: Bool { rawValue.hasPrefix("popular_") }
}

public struct AnalyticsRank: Decodable, Sendable {
	public let title: String?
	public let viewer: String?
	public let platform: String?
	public let plays: Int?
	public let viewers: Int?
	public let seconds: Int?
	let userID: String?
	let key: String?
	let parent: String?
	let live: Bool

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		title = fields["title"]
		viewer = fields["friendly_name"] ?? fields["user"]
		platform = fields["platform"]
		plays = fields.integer("total_plays")
		viewers = fields.integer("users_watched")
		seconds = fields.integer("total_duration")
		userID = fields.integer("user_id").map { String($0) }
		key = fields.integer("rating_key").map { String($0) }
		parent = fields.integer("grandparent_rating_key").map { String($0) }
		live = fields.flag("live") == true
	}
}

private struct AnalyticsResponse: Decodable, Sendable {
	let card: String
	let metric: String?
	let rows: [AnalyticsRank]

	enum CodingKeys: String, CodingKey {
		case card = "stat_id"
		case metric = "stat_type"
		case rows
	}
}

public enum AnalyticsGraph: String, CaseIterable, Sendable {
	case concurrency = "get_concurrent_streams_by_stream_type"
	case dates = "get_plays_by_date"
	case weekdays = "get_plays_by_dayofweek"
	case hours = "get_plays_by_hourofday"
	case months = "get_plays_per_month"
	case source = "get_plays_by_source_resolution"
	case output = "get_plays_by_stream_resolution"
	case decisions = "get_plays_by_stream_type"
	case platforms = "get_plays_by_top_10_platforms"
	case viewers = "get_plays_by_top_10_users"
	case platformDecisions = "get_stream_type_by_top_10_platforms"
	case viewerDecisions = "get_stream_type_by_top_10_users"
}

private struct AnalyticsScalar: Decodable, Sendable {
	let text: String?

	init(from decoder: Decoder) throws {
		let value = try decoder.singleValueContainer()
		if value.decodeNil() {
			text = nil
		} else if let number = try? value.decode(Int.self) {
			text = String(number)
		} else {
			text = try value.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines)
		}
	}
}

public struct AnalyticsPoint: Identifiable, Sendable {
	public let id: Int
	public let category: String
	public let series: String
	public let value: Int?
}

public struct AnalyticsData: Decodable, Sendable {
	private struct Series: Decodable, Sendable {
		let name: String
		let data: [AnalyticsScalar]
	}
	private let categories: [AnalyticsScalar]
	private let series: [Series]
	public var names: [String] { series.map(\.name) }
	var labels: [String] { categories.compactMap(\.text) }

	// Keep the server's positional alignment, including duplicate labels and absent samples.
	public func points(series index: Int) -> [AnalyticsPoint] {
		guard series.indices.contains(index) else { return [] }
		let line = series[index]
		return categories.enumerated().map { offset, category in
			let sample = line.data.indices.contains(offset) ? line.data[offset].text.flatMap(Int.init) : nil
			return AnalyticsPoint(
				id: offset, category: category.text ?? "", series: line.name, value: sample.flatMap { $0 >= 0 ? $0 : nil })
		}
	}
}

extension TautulliClient {
	public func rankings(
		_ card: AnalyticsCard, days: Int, library: String, duration: Bool
	) async throws -> [AnalyticsRank] {
		let byTime = duration && !card.popularity
		var parameters = [
			"stat_id": card.rawValue, "time_range": String(days), "stats_type": byTime ? "duration" : "plays",
			"grouping": "0", "stats_count": "10", "include_archived": "1",
		]
		if !library.isEmpty { parameters["section_id"] = library }
		let result: AnalyticsResponse = try await request("get_home_stats", parameters: parameters)
		guard result.card == card.rawValue else { throw TautulliError.malformed }
		if !card.popularity, let metric = result.metric, metric != (byTime ? "total_duration" : "total_plays") {
			throw TautulliError.malformed
		}
		return result.rows
	}

	public func analyticsGraph(_ graph: AnalyticsGraph, days: Int) async throws -> AnalyticsData {
		var parameters = ["time_range": graph == .months ? "12" : String(days), "include_archived": "1"]
		if graph != .concurrency {
			parameters["grouping"] = "0"
			parameters["y_axis"] = "plays"
		}
		return try await request(graph.rawValue, parameters: parameters)
	}
}
