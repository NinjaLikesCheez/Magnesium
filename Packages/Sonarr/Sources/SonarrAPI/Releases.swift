import Foundation

public enum ReleaseScope: Hashable, Identifiable, Sendable {
	case episode(Int, Int)
	case season(Int, Int)
	case rss
	public var id: Self { self }
	public var series: Int? {
		switch self {
		case .episode(let id, _), .season(let id, _): id
		case .rss: nil
		}
	}
	public var query: Client.Query {
		switch self {
		case .episode(_, let id): [.init(name: "episodeId", value: String(id))]
		case .season(let id, let number):
			[.init(name: "seriesId", value: String(id)), .init(name: "seasonNumber", value: String(number))]
		case .rss: []
		}
	}
}

public struct Release: Decodable, Identifiable, Sendable {
	public struct Match: Decodable, Sendable { public let id: Int }
	public let guid, title: String
	public let indexerId: Int
	public let indexer, releaseGroup, infoUrl, `protocol`, seriesTitle: String?
	public let age, seeders, leechers, customFormatScore, indexerFlags, mappedSeriesId, mappedSeasonNumber,
		seasonNumber: Int?
	public let size: Int64?
	public let quality: EpisodeFile.Quality?
	public let languages, customFormats: [Named]?
	public let fullSeason, temporarilyRejected, rejected, downloadAllowed: Bool?
	public let mappedEpisodeNumbers, episodeNumbers, mappedAbsoluteEpisodeNumbers: [Int]?
	public let mappedEpisodeInfo: [Match]?
	public let rejections: [String]?
	public var id: String { "\(indexerId):\(guid)" }
	public var flagged: Bool { rejected == true || temporarilyRejected == true || rejections?.isEmpty == false }
	public var info: URL? {
		guard let infoUrl, let url = URL(string: infoUrl), url.scheme == "https", url.host?.isEmpty == false,
			url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
		else { return nil }
		return url
	}
}
extension Client {
	public func releases(_ scope: ReleaseScope) async throws -> [Release] {
		let rows: [Release] = try await get("release", query: scope.query)
		var seen = Set<String>()
		return rows.filter { seen.insert($0.id).inserted }
	}
}
