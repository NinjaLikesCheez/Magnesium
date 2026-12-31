import Foundation

/// Existing folders use their full server path, never a generated movie or download destination.
package struct LibraryImportItem: Encodable, Sendable {
	let tmdbId: Int
	let path: String
	let qualityProfileId: Int
	let minimumAvailability: MovieAvailability
	let monitored: Bool

	package init(
		tmdbId: Int, path: String, qualityProfileId: Int, minimumAvailability: MovieAvailability, monitored: Bool
	) {
		self.tmdbId = tmdbId
		self.path = path
		self.qualityProfileId = qualityProfileId
		self.minimumAvailability = minimumAvailability
		self.monitored = monitored
	}
}

extension RadarrClient {
	/// A 200 can contain only a subset. Never pair results by array position.
	package func importLibrary(_ items: [LibraryImportItem]) async throws -> Set<Int> {
		var paths: [Int: Data] = [:]
		var folders = Set<Data>()
		guard !items.isEmpty else { throw RadarrError.validation }
		for item in items {
			let path = Data(item.path.utf8)
			guard validID(item.tmdbId), validID(item.qualityProfileId), paths[item.tmdbId] == nil,
				item.path.contains(where: { !$0.isWhitespace }), !path.contains(0), folders.insert(path).inserted
			else { throw RadarrError.validation }
			paths[item.tmdbId] = path
		}
		let saved: [MovieSummary] = try await post("movie/import", body: items, expectedStatus: 200)
		var accepted = Set<Int>()
		var ids = Set<Int>()
		for movie in saved {
			guard validID(movie.id), ids.insert(movie.id).inserted, let id = movie.tmdbId,
				let path = movie.path, paths[id] == Data(path.utf8), accepted.insert(id).inserted
			else { throw RadarrWriteError.uncertain }
		}
		return accepted
	}
}
