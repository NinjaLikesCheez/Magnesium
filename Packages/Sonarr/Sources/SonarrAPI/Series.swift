import Foundation

public struct Series: Decodable, Sendable, Identifiable {
	public let id: Int
	public let title: String
	public let year: Int?
	public let monitored: Bool
	public let status, added, nextAiring, previousAiring: String?
	public let monitorNewItems: String?
	public let alternateTitles: [NamedTitle]?
	public let statistics: ProgressStats?
	public let network, overview, certification, seriesType, path, imdbId: String?
	public let runtime, qualityProfileId, tvdbId: Int?
	public let genres: [String]?
	public let tags: [Int]?
	public let ratings: Rating?
	public let seasons: [Season]?
	public struct NamedTitle: Decodable, Sendable { public let title: String }
}

public struct ProgressStats: Decodable, Sendable {
	public let episodeCount, episodeFileCount: Int
	public let sizeOnDisk: Int64?
	public var missing: Int { max(0, episodeCount - episodeFileCount) }
	public var fraction: Double? { episodeCount > 0 ? min(1, Double(episodeFileCount) / Double(episodeCount)) : nil }
}

extension Client {
	public func series() async throws -> [Series] { try await decode(.getSeries()) }
	public func poster(_ id: Int) async throws -> Data {
		try await send(.getMediaCoverBySeriesIdByFilename(seriesId: id, filename: "poster.jpg"))
	}
	public func fanart(_ id: Int) async throws -> Data {
		try await send(.getMediaCoverBySeriesIdByFilename(seriesId: id, filename: "fanart.jpg"))
	}
}
