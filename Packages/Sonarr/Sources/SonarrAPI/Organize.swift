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
		let rows: [RenamePreview] = try await decode(.getRename(seriesId: id, seasonNumber: season))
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
		let body: Data
		if all {
			guard season == nil, ids.count == fresh.count else { throw ConfigError.outdated }
			struct RenameSeries: Encodable {
				let name = "RenameSeries"
				let seriesIds: [Int]
			}
			body = try JSONEncoder().encode(RenameSeries(seriesIds: shows.map(\.id)))
		} else {
			guard shows.count == 1 else { throw ConfigError.outdated }
			struct RenameFiles: Encodable {
				let name = "RenameFiles"
				let seriesId: Int
				let files: [Int]
			}
			body = try JSONEncoder().encode(RenameFiles(seriesId: show.id, files: ids.sorted()))
		}
		return try await submitCommand(body)
	}
}
