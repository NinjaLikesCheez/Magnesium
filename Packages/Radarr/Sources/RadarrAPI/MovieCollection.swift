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

// Picker labels alone cannot detect an in-place change to a quality rule or tag.
private enum CollectionMetadata: Decodable, Equatable, Sendable {
	case text(String), flag(Bool), number(Decimal), object([String: CollectionMetadata]), list([CollectionMetadata]), null

	init(from decoder: Decoder) throws {
		let box = try decoder.singleValueContainer()
		if box.decodeNil() {
			self = .null
		} else if let value = try? box.decode(Bool.self) {
			self = .flag(value)
		} else if let value = try? box.decode(String.self) {
			self = .text(value)
		} else if let value = try? box.decode(Decimal.self) {
			self = .number(value)
		} else if let value = try? box.decode([Self].self) {
			self = .list(value)
		} else {
			self = .object(try box.decode([String: Self].self))
		}
	}
}

package struct CollectionOption<Value: Identifiable & Decodable & Equatable & Sendable>: Identifiable, Decodable,
	Equatable, Sendable where Value.ID == Int {
	package let value: Value
	package var id: Int { value.id }
	private let metadata: CollectionMetadata

	package init(from decoder: Decoder) throws {
		value = try Value(from: decoder)
		metadata = try CollectionMetadata(from: decoder)
		guard valid(value.id) else { throw RadarrError.invalidResponse }
	}
}

extension RadarrClient {
	package func collectionProfiles() async throws -> [CollectionOption<MovieAddChoices.Profile>] {
		let profiles: [CollectionOption<MovieAddChoices.Profile>] = try await get("qualityprofile")
		guard Set(profiles.map(\.id)).count == profiles.count,
			profiles.allSatisfy({ $0.value.name.contains { !$0.isWhitespace } }) else { throw RadarrError.invalidResponse }
		return profiles
	}

	package func collectionTags() async throws -> [CollectionOption<MovieAddChoices.Tag>] {
		let tags: [CollectionOption<MovieAddChoices.Tag>] = try await get("tag")
		guard Set(tags.map(\.id)).count == tags.count,
			tags.allSatisfy({ $0.value.label.contains { !$0.isWhitespace } }) else { throw RadarrError.invalidResponse }
		return tags
	}
}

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
				let saved: [MovieCollection] = try await putBulk(.collections, body: body)
				guard saved.count == items.count, items.allSatisfy({ item in
					saved.contains { $0.id == item.id && $0.tmdbId == item.tmdbId }
				}) else { throw RadarrWriteError.uncertain }
			}
		} catch RadarrError.http(404) {
			throw RadarrWriteError.uncertain
		}
	}
}
