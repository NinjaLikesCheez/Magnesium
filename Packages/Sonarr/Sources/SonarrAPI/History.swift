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
	private var historyIncludes: Query {
		[.init(name: "includeSeries", value: "true"), .init(name: "includeEpisode", value: "true")]
	}
	public func history(_ scope: HistoryScope, filter: HistoryFilter, page: Int) async throws -> Page<HistoryEvent> {
		var query = historyIncludes
		if case .series(let id, let season) = scope {
			query.append(.init(name: "seriesId", value: String(id)))
			if let season { query.append(.init(name: "seasonNumber", value: String(season))) }
			let rows: [HistoryEvent] = try await get("history/series", query: query)
			return Page(page: 1, pageSize: max(1, rows.count), totalRecords: rows.count, records: rows)
		}
		query += [
			.init(name: "page", value: String(page)), .init(name: "pageSize", value: "30"),
			.init(name: "sortKey", value: "date"), .init(name: "sortDirection", value: "descending"),
		]
		if case .episode(let id) = scope { query.append(.init(name: "episodeId", value: String(id))) }
		if case .download(let id) = scope { query.append(.init(name: "downloadId", value: id)) }
		if !filter.download.isEmpty { query.append(.init(name: "downloadId", value: filter.download)) }
		for (name, value) in [
			("eventType", filter.event), ("seriesIds", filter.series), ("languages", filter.language),
			("quality", filter.quality),
		] {
			if let value { query.append(.init(name: name, value: String(value))) }
		}
		return try await get("history", query: query)
	}
	public func historySince(_ timestamp: String) async throws -> [HistoryEvent] {
		try await get("history/since", query: historyIncludes + [.init(name: "date", value: timestamp)])
	}
	public func markFailed(_ event: HistoryEvent) async throws {
		guard event.eligible else { throw Failure.invalidResponse }
		_ = try await fetch("history/failed/\(event.id)", method: "POST")
	}
}
