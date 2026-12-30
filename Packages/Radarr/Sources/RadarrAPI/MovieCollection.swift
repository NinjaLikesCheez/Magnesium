import Foundation

package struct MovieCollection: Decodable, Identifiable, Equatable, Sendable {
	package struct Member: Decodable, Equatable, Sendable {
		package let tmdbId, year: Int?
		package let title, status: String?
		package let isExisting, isExcluded: Bool?
	}

	package let id, tmdbId: Int
	package let title, rootFolderPath, minimumAvailability: String?
	package let qualityProfileId, missingMovies: Int?
	package let monitored, searchOnAdd: Bool?
	package let tags: Set<Int>?
	package let movies: [Member]?
}

/// Nil means unchanged on the bulk endpoint. Single PUT replaces every policy field.
package struct CollectionChanges: Equatable, Sendable {
	package var monitored, monitorMovies, searchOnAdd: Bool?
	package var qualityProfileId: Int?
	package var rootFolderPath: String?
	package var minimumAvailability: MovieAvailability?
	package var tags: Set<Int>?

	package init(
		monitored: Bool? = nil, monitorMovies: Bool? = nil, searchOnAdd: Bool? = nil,
		qualityProfileId: Int? = nil, rootFolderPath: String? = nil,
		minimumAvailability: MovieAvailability? = nil, tags: Set<Int>? = nil
	) {
		self.monitored = monitored
		self.monitorMovies = monitorMovies
		self.searchOnAdd = searchOnAdd
		self.qualityProfileId = qualityProfileId
		self.rootFolderPath = rootFolderPath
		self.minimumAvailability = minimumAvailability
		self.tags = tags
	}

	package init(_ item: MovieCollection) {
		monitored = item.monitored
		searchOnAdd = item.searchOnAdd
		qualityProfileId = item.qualityProfileId
		rootFolderPath = item.rootFolderPath
		minimumAvailability = item.minimumAvailability.flatMap(MovieAvailability.init(rawValue:))
		tags = item.tags ?? []
	}
}

private func valid(_ id: Int) -> Bool { id > 0 && Int32(exactly: id) != nil }

private struct CollectionPayload: Encodable, Sendable {
	let id, tmdbId: Int?
	let collectionIds: [Int]?
	let monitored, monitorMovies, searchOnAdd: Bool?
	let qualityProfileId: Int?
	let rootFolderPath: String?
	let minimumAvailability: MovieAvailability?
	let tags: [Int]?
}

extension RadarrClient {
	package func collections() async throws -> [MovieCollection] {
		let items: [MovieCollection] = try await get("collection")
		guard items.allSatisfy({ valid($0.id) && valid($0.tmdbId) }),
			Set(items.map(\.id)).count == items.count, Set(items.map(\.tmdbId)).count == items.count
		else { throw RadarrError.invalidResponse }
		return items
	}

	package func updateCollections(_ items: [MovieCollection], changes: CollectionChanges) async throws {
		let single = items.count == 1 ? items.first : nil
		guard !items.isEmpty, items.allSatisfy({ valid($0.id) && valid($0.tmdbId) }),
			Set(items.map(\.id)).count == items.count, changes != CollectionChanges(),
			changes.qualityProfileId.map(valid) != false, changes.tags?.allSatisfy(valid) != false,
			changes.rootFolderPath?.contains(where: { !$0.isWhitespace }) != false,
			changes.rootFolderPath?.utf8.contains(0) != true
		else { throw RadarrError.validation }
		let body = CollectionPayload(
			id: single?.id, tmdbId: single?.tmdbId, collectionIds: single == nil ? items.map(\.id).sorted() : nil,
			monitored: changes.monitored, monitorMovies: changes.monitorMovies, searchOnAdd: changes.searchOnAdd,
			qualityProfileId: changes.qualityProfileId, rootFolderPath: changes.rootFolderPath,
			minimumAvailability: changes.minimumAvailability, tags: changes.tags?.sorted())
		do {
			if let single {
				guard body.monitored != nil, body.monitorMovies == nil, body.searchOnAdd != nil, body.tags != nil,
					body.qualityProfileId != nil, body.rootFolderPath != nil, body.minimumAvailability != nil
				else { throw RadarrError.validation }
				let saved: MovieCollection = try await put("collection/\(single.id)", body: body, expectedStatus: 202)
				guard saved.id == single.id, saved.tmdbId == single.tmdbId else { throw RadarrWriteError.uncertain }
			} else {
				guard body.tags == nil else { throw RadarrError.validation }
				let saved: [MovieCollection] = try await put("collection", body: body, expectedStatus: 200)
				guard saved.count == items.count, items.allSatisfy({ item in
					saved.contains { $0.id == item.id && $0.tmdbId == item.tmdbId }
				}) else { throw RadarrWriteError.uncertain }
			}
		} catch RadarrError.http(404) {
			throw RadarrWriteError.uncertain
		}
	}
}
