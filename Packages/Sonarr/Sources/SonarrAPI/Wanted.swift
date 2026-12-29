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
		let order: SonarrV3.SortDirection = query.ascending ? .ascending : .descending
		if query.cutoff {
			return try await decode(
				.getWantedCutoff(
					page: page, pageSize: 30, sortKey: query.sort, sortDirection: order, includeSeries: true,
					includeEpisodeFile: true, monitored: query.monitored))
		}
		return try await decode(
			.getWantedMissing(
				page: page, pageSize: 30, sortKey: query.sort, sortDirection: order, includeSeries: true,
				monitored: query.monitored))
	}
}
