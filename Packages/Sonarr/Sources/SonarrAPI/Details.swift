import Foundation

public struct Rating: Decodable, Sendable {
	public let value: Double?
	public let votes: Int?
}
public struct Artwork: Decodable, Sendable {
	public let url, remoteUrl: String?
	public var address: URL? {
		guard let text = remoteUrl ?? url, let link = URL(string: text), link.scheme == "https",
			link.user == nil, link.password == nil, link.query == nil
		else { return nil }
		return link
	}
}
public struct Season: Decodable, Sendable {
	public let seasonNumber: Int
	public let monitored: Bool?
	public let statistics: ProgressStats?
	public let images: [Artwork]?
}
public struct Episode: Decodable, Sendable, Identifiable {
	public let id, seasonNumber, episodeNumber: Int
	public let episodeFileId, absoluteEpisodeNumber, sceneAbsoluteEpisodeNumber, sceneSeasonNumber,
		sceneEpisodeNumber: Int?
	public let title, airDate, airDateUtc, overview: String?
	public let monitored, hasFile: Bool
	public let images: [Artwork]?

	public var airtime: Date? {
		guard let airDateUtc else { return nil }
		return (try? Date(airDateUtc, strategy: .iso8601))
			?? (try? Date(airDateUtc, strategy: .iso8601.time(includingFractionalSeconds: true)))
	}
	public func numbering(type: String?) -> String {
		var parts = ["S\(seasonNumber)E\(episodeNumber)"]
		if type == "daily", let airDate { parts.append(airDate) }
		if let absoluteEpisodeNumber { parts.append("#\(absoluteEpisodeNumber)") }
		if let sceneSeasonNumber, let sceneEpisodeNumber {
			parts.append("Scene S\(sceneSeasonNumber)E\(sceneEpisodeNumber)")
		}
		if let sceneAbsoluteEpisodeNumber { parts.append("Scene #\(sceneAbsoluteEpisodeNumber)") }
		return parts.joined(separator: " · ")
	}
	public func availability(at now: Date) -> String {
		if hasFile { return "Available" }
		guard let airtime else { return "No file" }
		return airtime > now ? "Unaired" : "Missing"
	}
}
public struct Named: Decodable, Sendable {
	public let id: Int?
	public let name, label: String?
}
public struct EpisodeFile: Decodable, Sendable, Identifiable {
	public let id: Int
	public let relativePath, releaseGroup: String?
	public let size: Int64
	public let quality: Quality?
	public let languages, customFormats: [Named]?
	public let mediaInfo: Streams?
	public let customFormatScore: Int?
	public let qualityCutoffNotMet: Bool?
	public struct Quality: Decodable, Sendable {
		public let quality: Named?
		public let revision: Revision?
	}
	public struct Revision: Decodable, Sendable { public let version, real: Int? }
	public struct Streams: Decodable, Sendable {
		public let videoCodec, audioCodec, resolution, subtitles, audioLanguages: String?
		public let audioChannels: Double?
		public let audioStreamCount: Int?
	}
}

public struct FileIndex: Sendable {
	public let files: [Int: EpisodeFile]
	public var totalBytes: Int64 { files.values.reduce(0) { $0 + $1.size } }
	public init(_ records: [EpisodeFile]) {
		files = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
	}
	public func file(for episode: Episode) -> EpisodeFile? {
		guard let id = episode.episodeFileId, id > 0 else { return nil }
		return files[id]
	}
}

extension Client {
	public func details(_ id: Int) async throws -> Series {
		try await get("series/\(id)", query: [URLQueryItem(name: "includeSeasonImages", value: "true")])
	}
	public func episodes(_ id: Int) async throws -> [Episode] {
		try await get(
			"episode",
			query: [URLQueryItem(name: "seriesId", value: String(id)), URLQueryItem(name: "includeImages", value: "true")])
	}
	public func files(_ id: Int) async throws -> FileIndex {
		try await FileIndex(get("episodefile", query: [URLQueryItem(name: "seriesId", value: String(id))]))
	}
	public func tags() async throws -> [Named] { try await get("tag") }
	public func profiles() async throws -> [Named] { try await get("qualityprofile") }
}
