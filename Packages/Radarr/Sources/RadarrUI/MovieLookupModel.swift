import Foundation
import Observation
import RadarrAPI

extension MovieLookup {
	@Observable @MainActor final class Model {
		enum Destination: Hashable {
			case detail(Int)
			case preview(LookupMovie)
		}

		let session: RadarrSession
		private let generation: UUID
		private let pause: @MainActor () async throws -> Void
		var scope = MovieLookupQuery.Scope.title { didSet { reset() } }
		var text = "" { didSet { reset() } }
		var query: MovieLookupQuery? { MovieLookupQuery(scope, text) }
		private(set) var request: UUID?
		private(set) var results: [LookupMovie]?
		private(set) var selection: LookupMovie?
		private(set) var failed = false
		var problem: ConnectionForm.Model.Problem?
		var destination: Destination?

		init(
			session: RadarrSession,
			pause: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(350)) }
		) {
			self.session = session
			generation = session.generation
			self.pause = pause
		}

		private func reset() {
			results = nil
			selection = nil
			retry()
		}

		func retry() {
			problem = nil
			failed = false
			request = query == nil ? nil : UUID()
		}

		func select(_ movie: LookupMovie) {
			guard results?.contains(movie) == true else { return }
			selection = movie
			retry()
		}

		private func current(_ token: UUID) -> Bool {
			!Task.isCancelled && token == request && generation == session.generation
		}

		func run(_ token: UUID?) async {
			guard let token, current(token), let query else { return }
			do {
				if let selection {
					// An ID lookup can return id=0 even when the movie is already in this installation.
					let attempt = session.additions.pending(selection.tmdbId)
					let match = try await session.withClient { try await $0.libraryMovie(tmdbId: selection.tmdbId) }
					guard current(token) else { return }
					self.selection = nil
					if let match, let attempt {
						session.additions.release(selection.tmdbId, attempt: attempt, confirmation: .owned(match.id))
					}
					destination = match.map { .detail($0.id) } ?? .preview(selection)
				} else {
					// A partially typed TMDB number can also be a valid ID.
					try await pause()
					guard current(token) else { return }
					let movies = try await session.withClient { try await $0.lookupMovies(query) }
					guard current(token) else { return }
					results = movies
				}
			} catch {
				guard current(token) else { return }
				failed = true
				problem = ConnectionForm.Model.Problem(error)
			}
			request = nil
		}
	}
}
