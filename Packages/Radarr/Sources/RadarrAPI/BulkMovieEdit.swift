import Foundation

package struct BulkMovieEdit: Sendable {
	package enum Tags: String, Encodable, CaseIterable, Sendable { case add, remove, replace }

	package struct Draft: Sendable, Equatable {
		package var profile: Int?
		package var monitored: Bool?
		package var availability: MovieAvailability?
		package var tags: Tags?
		package var tagIDs: Set<Int> = []
		package var root: Int?
		package var move = false
		package init() {}
	}

	package struct Review: Sendable {
		package let context: BulkMovieEdit
		package let draft: Draft
		package let entries: [MovieSettings.Review]
		package var root: String? { context.roots.first { $0.id == draft.root }?.path }
	}

	package let generation: UUID
	package let choices: MovieAddChoices
	package let roots: [RootFolder]
	package let selected: [MovieSettings]
	fileprivate let moving: Bool
	fileprivate let locations: [RadarrClient.Location]

	fileprivate var rootPaths: [Int: Data] {
		Dictionary(uniqueKeysWithValues: roots.map { ($0.id, Data($0.path.utf8)) })
	}

	package func review(_ draft: Draft) throws -> Review {
		guard draft.move == moving, !moving || draft.root != nil,
			draft.tags == nil || !draft.tagIDs.isEmpty || draft.tags == .replace,
			draft.tags == nil || draft.tagIDs.isSubset(of: choices.tags.map(\.id))
		else { throw RadarrError.validation }
		var targets = Set<String>()
		var entries: [MovieSettings.Review] = []
		for original in selected {
			var next = original.draft
			if let profile = draft.profile { next.profile = profile }
			if let availability = draft.availability { next.availability = availability }
			switch draft.tags {
			case .add: next.tags.formUnion(draft.tagIDs)
			case .remove: next.tags.subtract(draft.tagIDs)
			case .replace: next.tags = draft.tagIDs
			case nil: break
			}
			if let root = draft.root {
				guard let path = original.destination(root), targets.insert(path.serverKey).inserted,
					!moving || path != original.path else { throw RadarrError.validation }
				if path != original.path {
					next.root = root
					next.move = moving
				}
			}
			let changesMonitoring = draft.monitored != nil && draft.monitored != original.movie.summary.monitored
			guard next != original.draft || changesMonitoring else { continue }
			next.monitored = draft.monitored ?? original.movie.summary.monitored
			guard let entry = original.review(next) else { throw RadarrError.validation }
			entries.append(entry)
		}
		return Review(context: self, draft: draft, entries: entries)
	}
}

extension RadarrClient {
	package func bulkMovies(_ scope: [Int: MovieSummary], generation: UUID, moving: Bool) async throws -> BulkMovieEdit {
		guard !scope.isEmpty else { throw RadarrError.validation }
		async let options = movieAddChoices()
		async let folders = rootFolders()
		let library: [MovieDetails] = try await get("movie")
		try validateMovieIDs(library.map(\.summary))
		let choices = try await options
		let roots = try await folders
		let matches = library.filter { scope[$0.summary.id] != nil }.sorted { $0.summary.id < $1.summary.id }
		guard matches.count == scope.count else { throw RadarrError.validation }
		var selected: [MovieSettings] = []
		for movie in matches {
			let id = movie.summary.id
			guard scope[id]?.id == id, movie.summary.tmdbId == scope[id]?.tmdbId,
				movie.metadata.movieFile?.movieId ?? id == id else { throw RadarrError.validation }
			let folder: String
			if moving {
				// BulkMoveMovieCommand regenerates the name; path-only edits keep the relative path.
				struct Folder: Decodable { let folder: String }
				let resource: Folder = try await get("movie/\(id)/folder")
				folder = resource.folder
			} else {
				folder = relativeFolder(movie, roots: roots)
			}
			selected.append(try MovieSettings(movie: movie, choices: choices, roots: roots, folder: folder))
		}
		let locations = library.map { Location(id: $0.summary.id, path: $0.metadata.path ?? "") }
		return BulkMovieEdit(
			generation: generation, choices: choices, roots: roots, selected: selected, moving: moving, locations: locations)
	}

	// Only offer path changes for direct children. Never flatten a nested library.
	private func relativeFolder(_ movie: MovieDetails, roots: [RootFolder]) -> String {
		guard let path = movie.metadata.path, let split = path.lastIndex(where: { $0 == "/" || $0 == "\\" }),
			let root = movie.metadata.rootFolderPath, roots.contains(where: { $0.path.utf8.elementsEqual(root.utf8) })
		else { return "" }
		let separator = root.contains("\\") ? "\\" : "/"
		let parent = root.hasSuffix(separator) ? root : root + separator
		guard path[...split].utf8.elementsEqual(parent.utf8) else { return "" }
		return String(path[path.index(after: split)...])
	}

	private struct EditorBody: Encodable, Sendable {
		let movieIds: [Int]
		let qualityProfileId: Int?
		let monitored: Bool?
		let minimumAvailability: MovieAvailability?
		let applyTags: BulkMovieEdit.Tags?
		let tags: [Int]?
		let rootFolderPath: String?
		let moveFiles: Bool?
	}

	private func revalidate(_ review: BulkMovieEdit.Review) async throws -> BulkMovieEdit.Review {
		let old = review.context
		let scope = Dictionary(uniqueKeysWithValues: old.selected.map { ($0.movie.summary.id, $0.movie.summary) })
		let fresh = try await bulkMovies(scope, generation: old.generation, moving: review.draft.move)
		let updated = try fresh.review(review.draft)
		guard Set(old.choices.profiles) == Set(fresh.choices.profiles), Set(old.choices.tags) == Set(fresh.choices.tags),
			review.root.map({ Data($0.utf8) }) == updated.root.map({ Data($0.utf8) }),
			review.entries.map(\.id) == updated.entries.map(\.id),
			zip(review.entries, updated.entries).allSatisfy({ $0.path.utf8.elementsEqual($1.path.utf8) })
		else { throw RadarrError.validation }
		for (before, now) in zip(old.selected, fresh.selected) {
			guard before.draft == now.draft, before.path.utf8.elementsEqual(now.path.utf8),
				before.movie.summary.monitored == now.movie.summary.monitored,
				before.movie.summary.movieFileId == now.movie.summary.movieFileId,
				before.movie.metadata.movieFile?.relativePath == now.movie.metadata.movieFile?.relativePath,
				before.movie.metadata.movieFile?.size == now.movie.metadata.movieFile?.size
			else { throw MovieEditConflict(current: now.movie) }
		}
		return updated
	}

	package func saveBulk(_ review: BulkMovieEdit.Review) async throws {
		guard !review.entries.isEmpty else { throw RadarrError.validation }
		let draft = review.draft
		let fresh = try await revalidate(review)
		if draft.root != nil {
			for entry in fresh.entries where entry.changesPath {
				try await validateDestination(entry, fresh: entry.original, library: fresh.context.locations)
			}
			// Disk evidence applies only to the root topology checked above.
			let latest = try await revalidate(review).context
			guard latest.rootPaths == fresh.context.rootPaths,
				Set(latest.locations.map { Data($0.path.utf8) }) == Set(fresh.context.locations.map { Data($0.path.utf8) })
			else { throw RadarrError.validation }
		}
		let body = EditorBody(
			movieIds: review.entries.map(\.id), qualityProfileId: draft.profile, monitored: draft.monitored,
			minimumAvailability: draft.availability, applyTags: draft.tags,
			tags: draft.tags == nil ? nil : draft.tagIDs.sorted(),
			rootFolderPath: review.root, moveFiles: draft.root == nil ? nil : draft.move)
		// Even a full response is not a move receipt. The caller verifies every entry with GETs.
		do {
			let _: [MovieSummary] = try await putBulk(.movies, body: body)
		} catch RadarrError.http(404) {
			// The controller can enqueue moves before resolving the response resources.
			throw RadarrWriteError.uncertain
		}
	}
}
