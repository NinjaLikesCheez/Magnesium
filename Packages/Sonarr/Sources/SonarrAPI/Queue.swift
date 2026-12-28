import Foundation

public struct QueueSummary: Decodable, Sendable {
	public let totalCount, count, unknownCount: Int
	public let errors, warnings, unknownErrors, unknownWarnings: Bool
}

public struct QueueEntry: Decodable, Sendable, Identifiable {
	public struct Notice: Decodable, Sendable { public let title: String?; public let messages: [String]? }
	public let id: Int
	public let seriesId, episodeId, seasonNumber, customFormatScore: Int?
	public let series: Series?
	public let episode: Episode?
	public let languages, customFormats: [Named]?
	public let quality: EpisodeFile.Quality?
	public let size, sizeleft: Double?
	public let title, estimatedCompletionTime, timeleft, status, trackedDownloadStatus, trackedDownloadState: String?
	public let errorMessage, downloadId, `protocol`, downloadClient, indexer, outputPath: String?
	public let downloadClientHasPostImportCategory: Bool?
	public let statusMessages: [Notice]?
	public var progress: Double? {
		guard let size, size > 0, let sizeleft else { return nil }
		return min(1, max(0, 1 - sizeleft / size))
	}
	public var state: String {
		let tracking = trackedDownloadState?.lowercased() ?? ""
		if errorMessage?.isEmpty == false || trackedDownloadStatus == "error" || status == "failed" { return "Failed" }
		if trackedDownloadStatus == "warning" || status == "warning" { return "Warning" }
		if status == "delay" { return "Delayed" }
		if tracking == "importing" || tracking == "importpending" { return "Importing" }
		if status == "completed" && `protocol` == "torrent" && tracking == "imported" { return "Seeding" }
		return status?.capitalized ?? "Unknown"
	}
}

public struct QueueFilter: Equatable, Sendable {
	public var unknown = true
	public var seriesIds, quality, languages: Int?
	public var status = "", source = "", sort = "progress"
	public var ascending = false
	public init() {}
}

extension Client {
	public func queueStatus() async throws -> QueueSummary { try await get("queue/status") }
	public func queue(_ filter: QueueFilter, page: Int, limit: Int = 30) async throws -> Page<QueueEntry> {
		var query: Query = [
			.init(name: "page", value: String(page)), .init(name: "pageSize", value: String(limit)),
			.init(name: "includeUnknownSeriesItems", value: String(filter.unknown)),
			.init(name: "includeSeries", value: "true"),
			.init(name: "includeEpisode", value: "true"), .init(name: "sortKey", value: filter.sort),
			.init(name: "sortDirection", value: filter.ascending ? "ascending" : "descending"),
		]
		for (name, value) in [
			("seriesIds", filter.seriesIds), ("quality", filter.quality), ("languages", filter.languages),
		] {
			if let value { query.append(.init(name: name, value: String(value))) }
		}
		if !filter.source.isEmpty { query.append(.init(name: "protocol", value: filter.source)) }
		if !filter.status.isEmpty { query.append(.init(name: "status", value: filter.status)) }
		return try await get("queue", query: query)
	}
	public func queueDetails(series: Int, episode: Int?) async throws -> [QueueEntry] {
		var query: Query = [.init(name: "seriesId", value: String(series)), .init(name: "includeEpisode", value: "true")]
		if let episode { query.append(.init(name: "episodeIds", value: String(episode))) }
		return try await get("queue/details", query: query)
	}
}
