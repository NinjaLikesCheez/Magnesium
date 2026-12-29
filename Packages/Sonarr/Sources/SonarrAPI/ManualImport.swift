import Foundation

public enum ImportMode: String, CaseIterable, Sendable, Codable {
	case auto, move, copy
}

public struct ImportEdits: Sendable {
	public var series: Series?
	public var season: Int?
	public var episodes: Set<Int>?
	public var quality: Named?
	public var languages: [Named]?
	public var group, releaseType: String?
	public var flags: Int?
	public init() {}
}

extension ImportRow {
	public var readyToImport: Bool {
		matched && !blocked && series?.path?.isEmpty == false && quality?.quality?.id != nil && languages?.isEmpty == false
	}
	public func confirmed(by events: [HistoryEvent]) -> Bool {
		let matches = events.filter { event in
			(event.eventType == "downloadFolderImported" || event.eventType == "seriesFolderImported")
				&& event.seriesId == series?.id
				&& event.fields.contains { key, value in key.lowercased() == "droppedpath" && value == path }
		}
		guard let episodes, !episodes.isEmpty else { return false }
		let imported = Set(matches.map(\.episodeId))
		return episodes.allSatisfy { imported.contains($0.id) }
	}
}

private struct ImportFile: Encodable {
	let path: String
	let seriesId: Int
	let episodeIds: [Int]
	let seasonNumber, episodeFileId: Int?
	let folderName, downloadId, releaseGroup, releaseType: String?
	let indexerFlags: Int
	let quality: EpisodeFile.Quality
	let languages: [Named]
	init(_ row: ImportRow, edits: ImportEdits) throws {
		guard let series = edits.series ?? row.series else { throw Failure.invalidResponse }
		path = row.path
		seriesId = series.id
		let changed = series.id != row.series?.id
		seasonNumber = edits.season ?? (changed ? nil : row.seasonNumber)
		let reset = changed || seasonNumber != row.seasonNumber
		episodeIds = edits.episodes?.sorted() ?? (reset ? [] : row.episodes?.map(\.id) ?? [])
		episodeFileId = row.episodeFileId
		folderName = row.folderName
		downloadId = row.downloadId
		releaseGroup = edits.group ?? row.releaseGroup
		releaseType = edits.releaseType ?? row.releaseType ?? "unknown"
		indexerFlags = edits.flags ?? row.indexerFlags ?? 0
		let original = row.quality
		let unknown = Named(id: 0, name: "Unknown", label: nil)
		quality = EpisodeFile.Quality(
			quality: edits.quality ?? original?.quality ?? unknown, revision: original?.revision ?? .init(version: 1, real: 0)
		)
		languages = edits.languages ?? row.languages ?? []
	}
}

extension Client {
	public func recheck(_ rows: [ImportRow], edits: ImportEdits) async throws -> [ImportRow] {
		guard !rows.isEmpty else { throw Failure.invalidResponse }
		let payload = try rows.map { try ImportFile($0, edits: edits) }
		let body = try JSONEncoder().encode(payload)
		let data = try await fetch("manualimport", method: "POST", body: body)
		let response = try JSONDecoder().decode([ImportRow].self, from: data)
		guard response.count == rows.count else { throw Failure.invalidResponse }
		var seen = Set<String>()
		return try rows.map { original in
			guard let item = response.first(where: { $0.path == original.path }), seen.insert(item.path).inserted else {
				throw Failure.invalidResponse
			}
			var updated = original
			updated.series = edits.series ?? original.series
			updated.seasonNumber = item.seasonNumber
			updated.episodes = item.episodes
			updated.quality = item.quality
			updated.languages = item.languages
			updated.rejections = item.rejections
			updated.customFormats = item.customFormats
			updated.customFormatScore = item.customFormatScore
			updated.releaseGroup = item.releaseGroup
			updated.indexerFlags = item.indexerFlags
			updated.releaseType = item.releaseType
			return updated
		}
	}
	public func manualImport(_ rows: [ImportRow], mode: ImportMode) async throws -> SonarrJob {
		struct Command: Encodable {
			let name = "ManualImport"
			let importMode: ImportMode
			let files: [ImportFile]
		}
		guard !rows.isEmpty, rows.allSatisfy(\.readyToImport), Set(rows.map(\.path)).count == rows.count else {
			throw Failure.invalidResponse
		}
		let files = try rows.map { try ImportFile($0, edits: ImportEdits()) }
		let command = Command(importMode: mode, files: files)
		return try await importCommand(JSONEncoder().encode(command))
	}
}
