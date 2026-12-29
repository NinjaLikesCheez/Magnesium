import Foundation

public struct WantedQuery: Equatable, Sendable {
	public var cutoff = false
	public var monitored = true
	public var sort = "episodes.airDateUtc"
	public var ascending = false
	public init() {}
}

public struct WantedEntry: Decodable, Identifiable, Sendable {
	public let episode: Episode
	public let series: Series?
	public let seriesId: Int
	public let episodeFile: EpisodeFile?
	public var id: Int { episode.id }
	private enum CodingKeys: String, CodingKey { case series, seriesId, episodeFile }
	public init(from decoder: Decoder) throws {
		episode = try Episode(from: decoder)
		let data = try decoder.container(keyedBy: CodingKeys.self)
		series = try data.decodeIfPresent(Series.self, forKey: .series)
		seriesId = try data.decode(Int.self, forKey: .seriesId)
		episodeFile = try data.decodeIfPresent(EpisodeFile.self, forKey: .episodeFile)
	}
}

extension Client {
	public func wanted(_ query: WantedQuery, page: Int) async throws -> Page<WantedEntry> {
		var items: Query = [
			.init(name: "page", value: String(page)), .init(name: "pageSize", value: "30"),
			.init(name: "includeSeries", value: "true"), .init(name: "monitored", value: String(query.monitored)),
			.init(name: "sortKey", value: query.sort),
			.init(name: "sortDirection", value: query.ascending ? "ascending" : "descending"),
		]
		if query.cutoff { items.append(.init(name: "includeEpisodeFile", value: "true")) }
		return try await get(query.cutoff ? "wanted/cutoff" : "wanted/missing", query: items)
	}
}
