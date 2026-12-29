import Foundation

public struct RenamePreview: Decodable, Identifiable, Equatable, Sendable {
	public let seriesId, seasonNumber, episodeFileId: Int
	public let existingPath, newPath: String
	public var id: Int { episodeFileId }
	public static func unique(_ rows: [Self]) throws -> [Self] {
		var seen: [Int: Self] = [:]
		for row in rows {
			guard row.id > 0, seen[row.id] == nil || seen[row.id] == row else { throw ConfigError.outdated }
			seen[row.id] = row
		}
		guard Set(seen.values.map(\.newPath)).count == seen.count else { throw ConfigError.outdated }
		return seen.values.sorted { $0.id < $1.id }
	}
}
extension Client {
	public func previewNames(_ id: Int, season: Int?) async throws -> [RenamePreview] {
		var query: Query = [.init(name: "seriesId", value: String(id))]
		if let season { query.append(.init(name: "seasonNumber", value: String(season))) }
		let rows: [RenamePreview] = try await get("rename", query: query)
		guard rows.allSatisfy({ $0.seriesId == id }) else { throw ConfigError.outdated }
		return try RenamePreview.unique(rows)
	}
	public func organize(
		_ shows: [Series], season: Int?, preview: [RenamePreview], ids: Set<Int>, all: Bool
	) async throws -> SonarrJob {
		try await checkSelection(shows)
		var fresh: [RenamePreview] = []
		for show in shows { fresh += try await previewNames(show.id, season: season) }
		guard fresh == preview, !ids.isEmpty, ids.isSubset(of: fresh.map(\.id)), let show = shows.first else {
			throw ConfigError.outdated
		}
		let body: Wire
		if all {
			guard season == nil, ids.count == fresh.count else { throw ConfigError.outdated }
			body = .map(["name": .text("RenameSeries"), "seriesIds": .list(shows.map { .int($0.id) })])
		} else {
			guard shows.count == 1 else { throw ConfigError.outdated }
			body = .map(["name": .text("RenameFiles"), "seriesId": .int(show.id), "files": .list(ids.sorted().map(Wire.int))])
		}
		let data = try await fetch("command", method: "POST", body: JSONEncoder().encode(body))
		return try JSONDecoder().decode(SonarrJob.self, from: data)
	}
}
