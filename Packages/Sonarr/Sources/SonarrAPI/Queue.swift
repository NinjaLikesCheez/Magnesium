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
	public func queueStatus() async throws -> QueueSummary { try await decode(.getQueueStatus()) }
	public func queue(_ filter: QueueFilter, page: Int, limit: Int = 30) async throws -> Page<QueueEntry> {
		let source = SonarrV3.DownloadProtocol(rawValue: filter.source)
		let status = SonarrV3.QueueStatus(rawValue: filter.status)
		guard filter.source.isEmpty || source != nil, filter.status.isEmpty || status != nil else {
			throw Failure.invalidResponse
		}
		return try await decode(
			.getQueue(
				page: page, pageSize: limit, sortKey: filter.sort, sortDirection: filter.ascending ? .ascending : .descending,
				includeUnknownSeriesItems: filter.unknown, includeSeries: true, includeEpisode: true,
				seriesIds: filter.seriesIds.map { [$0] }, protocol: source, languages: filter.languages.map { [$0] },
				quality: filter.quality.map { [$0] }, status: status.map { [$0] }))
	}
	public func queueDetails(series: Int, episode: Int?) async throws -> [QueueEntry] {
		try await decode(.getQueueDetails(seriesId: series, episodeIds: episode.map { [$0] }, includeEpisode: true))
	}
}
