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

	func matches(_ snapshot: CollectionSnapshot) -> Bool {
		items.allSatisfy { old in
			guard let item = snapshot.collection(old.tmdbId), item.id == old.id else { return false }
			if let value = changes.monitored, item.monitored != value { return false }
			if let value = changes.searchOnAdd, item.searchOnAdd != value { return false }
			if let value = changes.qualityProfileId, item.qualityProfileId != value { return false }
			if let value = changes.minimumAvailability, item.minimumAvailability != value.rawValue { return false }
			if let value = changes.rootFolderPath, item.rootFolderPath?.utf8.elementsEqual(value.utf8) != true { return false }
			if let value = changes.tags, item.tags != value { return false }
			if let value = changes.monitorMovies {
				guard let movies = old.movies else { return false }
				for movie in movies where movie.isExisting != false || snapshot.library[movie.tmdbId ?? 0] != nil {
					guard let id = movie.tmdbId, snapshot.library[id]?.monitored == value else { return false }
				}
			}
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

	static func read(_ client: RadarrClient) async throws -> Self {
		async let collections = client.collections()
		async let movies = client.movies()
		var library: [Int: MovieSummary] = [:]
		for movie in try await movies {
			guard let key = movie.tmdbId, key > 0 else { continue }
			guard library.updateValue(movie, forKey: key) == nil else { throw RadarrError.invalidResponse }
		}
		return try await Self(items: collections, library: library)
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
