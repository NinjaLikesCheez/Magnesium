import Foundation
import Observation
import RadarrAPI

extension Movies {
	@Observable @MainActor final class Model {
		let session: RadarrSession
		let edits: MovieEdits
		let saved: SavedMovieFilters.Model
		private let generation: UUID
		private let defaults: UserDefaults
		private let key: String
		private var request: UUID?
		private(set) var movies: [MovieSummary]?
		var covers: MovieCovers? { generation == session.generation ? session.covers : nil }
		private(set) var revision = UUID()
		private(set) var failed = false
		var isStale: Bool { failed && movies != nil }
		var problem: ConnectionForm.Model.Problem?
		var selected: Int?
		var bulkSelection: [Int: MovieSummary] = [:]

		func bulkContext(moving: Bool = false) async throws -> BulkMovieEdit {
			guard generation == session.generation else { throw CancellationError() }
			let scope = bulkSelection
			let result = try await session.withClient { [generation] in
				try await $0.bulkMovies(scope, generation: generation, moving: moving)
			}
			guard generation == session.generation, scope.mapValues(\.tmdbId) == bulkSelection.mapValues(\.tmdbId)
			else { throw CancellationError() }
			return result
		}

		var search = ""
		var choices: MovieChoices {
			didSet {
				guard generation == session.generation else { return }
				defaults.set(try? JSONEncoder().encode(choices), forKey: key)
			}
		}

		init(session: RadarrSession, defaults: UserDefaults) {
			self.session = session
			edits = session.edits
			saved = SavedMovieFilters.Model(session: session)
			generation = session.generation
			self.defaults = defaults
			let key = MovieChoices.key(session.installationID)
			self.key = key
			choices =
				defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(MovieChoices.self, from: $0) }
				?? MovieChoices()
			edits.observe(self)
		}

		func invalidateRemoved(_ ids: Set<Int>, replacements: [MovieSummary]) {
			request = nil
			let updated = ids.union(replacements.map(\.id))
			for id in updated { bulkSelection.removeValue(forKey: id) }
			movies?.removeAll { updated.contains($0.id) }
			movies?.append(contentsOf: replacements)
			if let selected, ids.contains(selected) { self.selected = nil }
			revision = UUID()
		}

		func apply(_ movie: MovieSummary) {
			guard let index = movies?.firstIndex(where: { $0.id == movie.id }) else { return }
			// An older in-flight library read must not undo the edit.
			request = nil
			movies?[index] = movie
			revision = UUID()
		}

		var liveRefreshBlocked: Bool { request != nil || !edits.saving.isEmpty }

		func refreshVisible() async {
			guard edits.saving.isEmpty else { return }
			await refresh()
		}

		func refresh() async {
			guard generation == session.generation, !Task.isCancelled else { return }
			let token = UUID()
			request = token
			defer { if request == token { request = nil } }
			do {
				let snapshot = try await session.withClient { try await $0.movies() }
				guard request == token, !Task.isCancelled, generation == session.generation else { return }
				movies = snapshot
				revision = UUID()
				if let selected, !snapshot.contains(where: { $0.id == selected }) { self.selected = nil }
				failed = false
				problem = nil
			} catch {
				guard request == token, !Task.isCancelled, generation == session.generation else { return }
				failed = true
				problem = ConnectionForm.Model.Problem(error)
			}
			if saved.active != nil { await saved.refresh() }
		}
	}
}
