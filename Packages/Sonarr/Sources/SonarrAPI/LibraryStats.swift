import Foundation

public struct StatsFilter: Equatable, Sendable {
	public var folder: String?
	public var tag, profile: Int?
	public var monitored: Bool?
	public var seriesType: String?
	public var excludeFolder = false
	public var excludeTag = false
	public var excludeProfile = false
	public var excludeType = false
	public init() {}
	var query: Client.Query {
		var result: Client.Query = []
		func append(_ key: String, _ value: String?, _ exclude: Bool) {
			guard let value else { return }
			result.append(.init(name: key, value: value))
			if exclude { result.append(.init(name: key + "Not", value: "true")) }
		}
		append("rootFolderPaths", folder, excludeFolder)
		append("tagIds", tag.map(String.init), excludeTag)
		append("qualityProfileIds", profile.map(String.init), excludeProfile)
		append("seriesTypes", seriesType, excludeType)
		append("monitored", monitored.map(String.init), false)
		return result
	}
}

public struct LibraryStats: Decodable, Sendable {
	public struct Breakdown: Decodable, Sendable {
		public let quality: Named?
		public let qualityProfileId, tagId, seriesCount: Int?
		public let label, name: String?
		public let episodeFileCount: Int
		public let sizeOnDisk: Int64
		public var title: String {
			for value in [quality?.name, label, name] {
				if let value, !value.isEmpty { return value }
			}
			if let id = qualityProfileId ?? tagId ?? quality?.id { return "Unavailable #\(id)" }
			return "Unknown"
		}
	}
	public let seriesCount, seasonCount, completedSeasonCount, totalEpisodeCount, episodeFileCount: Int
	public let monitoredSeriesCount, completedSeriesCount, continuingSeriesCount, endedSeriesCount,
		upcomingSeriesCount: Int?
	public let deletedSeriesCount, standardSeriesCount, dailySeriesCount, animeSeriesCount: Int?
	public let monitoredEpisodeCount, downloadedEpisodeCount, missingEpisodeCount, unairedEpisodeCount: Int
	public let sizeOnDisk: Int64
	public let qualityStatistics, tagStatistics, qualityProfileStatistics: [Breakdown]
	public var aired: Int { max(0, totalEpisodeCount - unairedEpisodeCount) }
	public var completion: Double? { seasonCount > 0 ? Double(completedSeasonCount) / Double(seasonCount) : nil }
}

extension Client {
	public func statistics(_ filter: StatsFilter) async throws -> LibraryStats {
		guard try await compatibility() == .previewReads else { throw Failure.unsupported }
		do {
			let bytes = try await previewRead(.statistics, query: filter.query)
			return try JSONDecoder().decode(LibraryStats.self, from: bytes)
		} catch Failure.path { throw Failure.unsupported }
	}
}
