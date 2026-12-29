import Foundation

public struct HistoryEvent: Decodable, Identifiable, Sendable {
	public let id, seriesId, episodeId: Int
	public let date, eventType: String
	public let sourceTitle, downloadId: String?
	public let series: Series?
	public let episode: Episode?
	public let quality: EpisodeFile.Quality?
	public let languages, customFormats: [Named]?
	public let customFormatScore: Int?
	// Imports outside a download client can have null values inside the data object.
	private let data: [String: String?]?
	public var eligible: Bool { eventType == "grabbed" && downloadId?.isEmpty == false }
	public static func safe(_ text: String) -> String {
		let lower = text.lowercased()
		return ["://", "magnet:", "apikey", "passkey", "token", "password", "authorization", "www."].contains(
			where: lower.contains) ? "Hidden for privacy" : text
	}
	public var fields: [String: String] {
		var values: [String: String] = [:]
		for (key, value) in data ?? [:] where Self.safe(key) == key && !key.lowercased().contains("url") {
			if let value { values[key] = Self.safe(value) }
		}
		return values
	}
	public static let titles = [
		"unknown", "grabbed", "seriesFolderImported", "downloadFolderImported", "downloadFailed", "episodeFileDeleted",
		"episodeFileRenamed", "downloadIgnored",
	]
	public var label: String {
		switch eventType {
		case "grabbed": "Grabbed"
		case "seriesFolderImported": "Library import"
		case "downloadFolderImported": "Downloaded file imported"
		case "downloadFailed": "Download failed"
		case "episodeFileDeleted": "File deleted"
		case "episodeFileRenamed": "File renamed"
		case "downloadIgnored": "Ignored"
		default: Self.safe(eventType)
		}
	}
}

public struct HistoryFilter: Equatable, Sendable {
	public var event, series, language, quality: Int?
	public var download = ""
	public init() {}
}
public enum HistoryScope: Equatable, Sendable {
	case all, episode(Int), series(Int, Int?), download(String)
}
extension Client {
	public func history(_ scope: HistoryScope, filter: HistoryFilter, page: Int) async throws -> Page<HistoryEvent> {
		var episodeID: Int?
		var downloadID = filter.download.isEmpty ? nil : filter.download
		switch scope {
		case .series(let id, let season):
			let rows: [HistoryEvent] = try await decode(
				.getHistorySeries(seriesId: id, seasonNumber: season, includeSeries: true, includeEpisode: true))
			return Page(page: 1, pageSize: max(1, rows.count), totalRecords: rows.count, records: rows)
		case .episode(let id): episodeID = id
		case .download(let id): downloadID = id
		case .all: break
		}
		return try await decode(
			.getHistory(
				page: page, pageSize: 30, sortKey: "date", sortDirection: .descending, includeSeries: true,
				includeEpisode: true, eventType: filter.event.map { [$0] }, episodeId: episodeID, downloadId: downloadID,
				seriesIds: filter.series.map { [$0] }, languages: filter.language.map { [$0] },
				quality: filter.quality.map { [$0] }))
	}
	public func historySince(_ timestamp: String) async throws -> [HistoryEvent] {
		guard let date = try? SonarrV3.date(timestamp) else { throw Failure.invalidResponse }
		return try await decode(.getHistorySince(date: date, includeSeries: true, includeEpisode: true))
	}
	public func markFailed(_ event: HistoryEvent) async throws {
		guard event.eligible else { throw Failure.invalidResponse }
		_ = try await bytes(.postHistoryFailedById(id: event.id))
	}
}
