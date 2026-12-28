import Foundation

/// Sonarr embeds the series alongside the episode fields, not under an episode key.
public struct Airing: Decodable, Identifiable, Sendable {
	public let episode: Episode
	public let series: Series
	public var id: Int { episode.id }
	public var premiere: Bool { episode.seasonNumber > 0 && episode.episodeNumber == 1 }
	public let runtime: Int?
	public let endTime: String?
	public var monitored: Bool { episode.monitored && series.monitored }
	public func onAir(at time: Date) -> Bool {
		guard monitored, !episode.hasFile, let start = episode.airtime, time >= start else { return false }
		if let endTime {
			let end =
				(try? Date(endTime, strategy: .iso8601))
				?? (try? Date(endTime, strategy: .iso8601.time(includingFractionalSeconds: true)))
			if let end { return time < end }
		}
		let minutes = (runtime ?? 0) > 0 ? runtime : series.runtime
		return time < start.addingTimeInterval(Double(minutes ?? 0) * 60)
	}
	private enum CodingKeys: String, CodingKey { case series, runtime, endTime }
	public init(from decoder: Decoder) throws {
		episode = try Episode(from: decoder)
		let values = try decoder.container(keyedBy: CodingKeys.self)
		series = try values.decode(Series.self, forKey: .series)
		runtime = try values.decodeIfPresent(Int.self, forKey: .runtime)
		endTime = try values.decodeIfPresent(String.self, forKey: .endTime)
	}
}

public struct ScheduleFilter: Codable, Hashable, Sendable {
	public var unmonitored = false
	public var tags: Set<Int> = []
	public var premieresOnly = false
	public init() {}
	var query: [URLQueryItem] {
		var items = [URLQueryItem(name: "unmonitored", value: String(unmonitored))]
		if !tags.isEmpty {
			items.append(URLQueryItem(name: "tags", value: tags.sorted().map(String.init).joined(separator: ",")))
		}
		return items
	}
}

public struct FeedOptions: Equatable, Sendable {
	public var filter: ScheduleFilter
	public var pastDays = 7
	public var futureDays = 28
	public var allDay = false
	public init(filter: ScheduleFilter) { self.filter = filter }
	var query: [URLQueryItem] {
		filter.query + [
			URLQueryItem(name: "pastDays", value: String(pastDays)),
			URLQueryItem(name: "futureDays", value: String(futureDays)),
			URLQueryItem(name: "premieresOnly", value: String(filter.premieresOnly)),
			URLQueryItem(name: "asAllDay", value: String(allDay)),
		]
	}

	static func validate(_ data: Data, excluding key: String) throws {
		guard let raw = String(data: data, encoding: .utf8) else { throw Failure.invalidResponse }
		let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		let unfolded = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n ", with: "")
			.replacingOccurrences(of: "\n\t", with: "")
		let decoded = unfolded.removingPercentEncoding ?? unfolded
		guard text.hasPrefix("BEGIN:VCALENDAR"), text.hasSuffix("END:VCALENDAR"),
			!raw.contains(key), !unfolded.contains(key), !decoded.contains(key),
			!decoded.localizedCaseInsensitiveContains("apikey="), !decoded.localizedCaseInsensitiveContains("X-Api-Key:")
		else { throw Failure.invalidResponse }
	}
}

extension Client {
	public func airings(in range: Range<Date>, filter: ScheduleFilter) async throws -> [Airing] {
		let query =
			filter.query + [
				URLQueryItem(name: "start", value: range.lowerBound.ISO8601Format()),
				URLQueryItem(name: "end", value: range.upperBound.ISO8601Format()),
				URLQueryItem(name: "includeSeries", value: "true"),
				URLQueryItem(name: "includeEpisodeImages", value: "true"),
			]
		let items: [Airing] = try await get("calendar", query: query)
		return items.filter { (filter.unmonitored || $0.monitored) && (!filter.premieresOnly || $0.premiere) }
	}
}
