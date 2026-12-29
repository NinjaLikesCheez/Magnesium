import Foundation

public struct FileChanges: Sendable {
	public var updates: Wire = .map([:])
	public init() {}
	public func data(_ rows: [Wire], series: Int, delete: Bool) throws -> Data {
		let ids = Set(rows.compactMap { $0["id"].integer })
		guard !rows.isEmpty, ids.count == rows.count, rows.allSatisfy({ $0["seriesId"].integer == series }) else {
			throw ConfigError.outdated
		}
		if delete { return try JSONEncoder().encode(["episodeFileIds": ids.sorted()]) }
		guard case .map(let fields) = updates, !fields.isEmpty else { throw ConfigError.outdated }
		return try JSONEncoder().encode(
			rows.map { row in
				var patch = Wire.map(["id": row["id"]])
				for field in ["languages", "sceneName", "releaseGroup", "indexerFlags", "releaseType"]
				where updates[field] != .null { patch[field] = updates[field] }
				var quality = row["quality"]
				if updates["quality"] != .null { quality["quality"] = updates["quality"] }
				if updates["version"] != .null { quality["revision"]["version"] = updates["version"] }
				if quality != row["quality"] { patch["quality"] = quality }
				return patch
			})
	}
}
extension Client {
	public func fileRows(_ id: Int) async throws -> [Wire] {
		try await decode(.getEpisodeFile(seriesId: id))
	}
	public func changeFiles(
		_ rows: [Wire], series: Int, changes: FileChanges, delete: Bool, links: [Int: Int]
	) async throws {
		let body = try changes.data(rows, series: series, delete: delete)
		let fresh = try await fileRows(series)
		let episodes = try await episodes(series)
		let ids = Set(rows.compactMap { $0["id"].integer })
		let current = episodes.filter { ids.contains($0.episodeFileId ?? -1) }
		guard rows.allSatisfy(fresh.contains), current.count == links.count,
			current.allSatisfy({ links[$0.id] == $0.episodeFileId })
		else { throw ConfigError.outdated }
		if delete {
			_ = try await bytes(.deleteEpisodeFileBulk(), preserving: body)
		} else {
			_ = try await bytes(.putEpisodeFileBulk(), preserving: body)
		}
	}
}
