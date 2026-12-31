import Foundation
import RadarrAPI

extension MovieCollection {
	var label: String {
		guard let title, title.contains(where: { !$0.isWhitespace }) else { return "Collection · TMDB \(tmdbId)" }
		return title
	}
}

struct CollectionPlan: Sendable {
	let items: [MovieCollection]
	let changes: CollectionChanges

	// RefreshCollections may add monitored movies immediately after the PUT. Only
	// the original TMDB/Radarr pairs can confirm edits to existing movies.
	struct Targets: Equatable, Sendable {
		var movieIDs: [Int: Int] = [:]
		var complete = true
	}

	func targets(in snapshot: CollectionSnapshot) -> Targets {
		var targets = Targets()
		guard changes.monitorMovies != nil else { return targets }
		for item in items {
			guard let members = item.movies else { targets.complete = false; continue }
			for member in members {
				guard let key = member.tmdbId, key > 0, Int32(exactly: key) != nil else {
					targets.complete = false
					continue
				}
				if let movie = snapshot.library[key] {
					if member.isExisting == false || movie.id <= 0 || Int32(exactly: movie.id) == nil {
						targets.complete = false
					}
					targets.movieIDs[key] = movie.id
				} else if member.isExisting != false {
					targets.complete = false
				}
			}
		}
		if Set(targets.movieIDs.values).count != targets.movieIDs.count { targets.complete = false }
		return targets
	}

	func matches(_ snapshot: CollectionSnapshot, targets: Targets) -> Bool {
		guard targets.complete, targets.movieIDs.allSatisfy({ key, id in
			guard let movie = snapshot.library[key] else { return false }
			return movie.id == id && movie.monitored == changes.monitorMovies
		}) else { return false }
		return items.allSatisfy { old in
			guard let item = snapshot.collection(old.tmdbId), item.id == old.id else { return false }
			if let value = changes.monitored, item.monitored != value { return false }
			if let value = changes.searchOnAdd, item.searchOnAdd != value { return false }
			if let value = changes.qualityProfileId, item.qualityProfileId != value { return false }
			if let value = changes.minimumAvailability, item.minimumAvailability != value.rawValue { return false }
			if let value = changes.rootFolderPath, item.rootFolderPath?.utf8.elementsEqual(value.utf8) != true { return false }
			if let value = changes.tags, item.tags != value { return false }
			return true
		}
	}
}

struct CollectionSnapshot: Sendable {
	struct Row: Identifiable {
		enum State: String {
			case owned = "On disk", missing = "Missing file", notAdded = "Not added", excluded = "Excluded"
			case unverified = "Location unverified"
			case existing = "In library · File unknown", unknown = "Metadata unavailable"
		}
		let id: Int
		let tmdb: Int?
		let title: String
		let state: State
		let eligible: Bool
	}

	let items: [MovieCollection]
	let library: [Int: MovieSummary]
	private(set) var libraryIdentified = true

	static func read(_ client: RadarrClient) async throws -> Self {
		async let collections = client.collections()
		async let movies = client.movies()
		var library: [Int: MovieSummary] = [:]
		let records = try await movies
		for movie in records {
			guard let key = movie.tmdbId, key > 0, Int32(exactly: key) != nil else { continue }
			guard library.updateValue(movie, forKey: key) == nil else { throw RadarrError.invalidResponse }
		}
		return try await Self(items: collections, library: library, libraryIdentified: library.count == records.count)
	}

	struct RefreshScope: Sendable {
		var rootPaths = Set<Data>()
		var profiles = Set<Int>()
		var tags = Set<Int>()
	}

	// An omitted member list or ambiguous membership cannot establish an empty preview.
	func refreshScope(after plan: CollectionPlan? = nil) -> RefreshScope? {
		var scope = RefreshScope()
		if plan?.items.count == 1 { return scope } // Single PUT does not enqueue a refresh.
		guard libraryIdentified else { return nil }
		let selected = Set(plan?.items.map(\.id) ?? [])
		var seen = Set<Int>()
		for item in items {
			let changes = selected.contains(item.id) ? plan?.changes : nil
			guard let monitored = changes?.monitored ?? item.monitored else { return nil }
			guard monitored else { continue }
			guard (changes?.searchOnAdd ?? item.searchOnAdd) != nil,
				let path = changes?.rootFolderPath ?? item.rootFolderPath,
				let profile = changes?.qualityProfileId ?? item.qualityProfileId, let tags = item.tags,
				membersKnown(item, seen: &seen) else { return nil }
			scope.rootPaths.insert(Data(path.utf8))
			scope.profiles.insert(profile)
			scope.tags.formUnion(tags)
		}
		return scope
	}

	private func membersKnown(_ item: MovieCollection, seen: inout Set<Int>) -> Bool {
		guard let members = item.movies else { return false }
		var missing = 0
		for member in members {
			guard let key = member.tmdbId, key > 0, Int32(exactly: key) != nil,
				seen.insert(key).inserted, member.isExisting == (library[key] != nil) else { return false }
			if library[key] != nil || member.isExcluded == true { continue }
			guard member.isExcluded == false, let status = member.status,
				["announced", "inCinemas", "released", "deleted"].contains(status) else { return false }
			missing += 1
		}
		if let count = item.missingMovies, missing != count { return false }
		return true
	}

	func collection(_ tmdb: Int) -> MovieCollection? { items.first { $0.tmdbId == tmdb } }

	func rows(_ item: MovieCollection, unverifiedMovieIDs: Set<Int> = []) -> [Row] {
		var seen = Set<Int>()
		return (item.movies ?? []).enumerated().compactMap { offset, member in
			let key = member.tmdbId.flatMap { $0 > 0 && Int32(exactly: $0) != nil ? $0 : nil }
			if let key, !seen.insert(key).inserted { return nil }
			let movie = key.flatMap { library[$0] }
			let state: Row.State
			if key == nil {
				state = .unknown
			} else if let movie, unverifiedMovieIDs.contains(movie.id) {
				state = .unverified
			} else if let present = movie?.filePresent {
				state = present ? .owned : .missing
			} else if movie != nil || member.isExisting == true {
				state = .existing
			} else {
				state = member.isExcluded == true ? .excluded : .notAdded
			}
			let title = member.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			let fallback = movie?.displayTitle ?? key.map { "TMDB \($0)" } ?? "Untitled movie"
			let year = (member.year ?? movie?.year).flatMap { $0 > 0 ? " (\($0))" : nil } ?? ""
			let eligible = state == .notAdded && member.isExcluded == false
				&& (member.status == "released" || member.status == "inCinemas")
			return Row(id: key ?? -offset - 1, tmdb: key, title: (title.isEmpty ? fallback : title) + year,
				state: state, eligible: eligible)
		}
	}

	struct Candidate: Identifiable, Equatable {
		let id: Int
		var tmdb: Int { id }
		let title: String
		let search: Bool?
	}

	/// Bulk edits enqueue a global refresh, including monitored collections outside the selection.
	func candidates(_ plan: CollectionPlan? = nil) -> [Candidate] {
		let targets = Set(plan?.items.map(\.id) ?? [])
		var seen = Set<Int>()
		return items.flatMap { item -> [Candidate] in
			let selected = targets.contains(item.id)
			if targets.count == 1 && !selected { return [] }
			let override = selected ? plan?.changes.monitored : nil
			guard (override ?? item.monitored) == true else { return [] }
			let search = selected ? plan?.changes.searchOnAdd ?? item.searchOnAdd : item.searchOnAdd
			return rows(item).compactMap { row in
				guard row.eligible, seen.insert(row.id).inserted else { return nil }
				return Candidate(id: row.id, title: row.title, search: search)
			}
		}
	}
}
