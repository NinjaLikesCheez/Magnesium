import Common
import Foundation
import Observation
import RadarrAPI

extension Discover {
	enum Source: String, CaseIterable {
		case all = "All Sources", recommended = "Recommendations", trending = "Trending", popular = "Popular"
		case lists = "Import Lists"

		func includes(_ pick: DiscoverMovie) -> Bool {
			switch self {
			case .all: true
			case .recommended: pick.recommended
			case .trending: pick.trending
			case .popular: pick.popular
			case .lists: !pick.lists.isEmpty
			}
		}
	}

	enum Action: String {
		case add = "Add", exclude = "Exclude"
	}

	struct Review: Identifiable {
		let id = UUID()
		let action: Action
		let movies: [LookupMovie]
	}

	enum Outcome: String {
		case owned = "In Library", excluded = "Excluded", failed = "Not completed", uncertain = "Check Radarr"
	}

	@Observable @MainActor final class Model {
		let session: RadarrSession
		private let generation: UUID
		private(set) var picks: [DiscoverMovie]?
		private(set) var selected: [LookupMovie] = []
		private(set) var results: [Int: Outcome] = [:]
		private typealias Attempt = RadarrSession.MovieReservations.Attempt
		private var pendingAttempts: [Int: Attempt] = [:]
		private(set) var busy = false
		private(set) var stale = false
		var problem: Problem?
		var source = Source.all
		var review: Review?

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
			restorePending()
		}

		private var current: Bool { session.generation == generation }
		var visible: [DiscoverMovie] { (picks ?? []).filter(source.includes) }
		var pending: Bool { results.values.contains(.uncertain) }
		var actionable: [LookupMovie] { selected.filter { results[$0.id] != .uncertain } }
		var ready: Bool { current && !busy && !stale && !actionable.isEmpty }

		func beginReview(_ action: Action) {
			guard ready, review == nil else { return }
			review = Review(action: action, movies: actionable)
		}

		func clearSelection() {
			guard !busy, review == nil else { return }
			selected.removeAll { results[$0.id] != .uncertain }
		}

		func toggle(_ pick: DiscoverMovie) {
			guard current, !busy, review == nil, !stale, !pick.existing, !pick.excluded,
				results[pick.id] == nil || results[pick.id] == .failed else { return }
			if selected.contains(where: { $0.id == pick.id }) {
				selected.removeAll { $0.id == pick.id }
			} else {
				selected.append(pick.movie)
			}
		}

		func refresh() async {
			guard current, !busy, review == nil else { return }
			busy = true
			defer { busy = false }
			do {
				let rows = try await session.withClient { try await $0.discoverMovies() }
				guard current, !Task.isCancelled else { return }
				picks = rows
				results = results.filter { $0.value == .failed }
				// Another model may have confirmed and released an attempt while the feed was loading.
				for id in pendingAttempts.keys { consumeConfirmation(for: id) }
				// Feed flags describe picks, not the outcome of a possibly newer write.
				for pick in rows where pick.existing || pick.excluded {
					guard results[pick.id] == nil || results[pick.id] == .failed else { continue }
					guard session.additions[pick.id] == nil, session.exclusions[pick.id] == nil else { continue }
					record(pick.existing ? .owned : .excluded, for: pick.id)
				}
				restorePending()
				stale = false
				problem = nil
			} catch {
				guard current, !Task.isCancelled else { return }
				stale = true
				problem = Problem(error)
			}
		}

		private func restorePending() {
			pendingAttempts.removeAll()
			for table in [session.additions, session.exclusions] {
				for (id, attempt) in table.attempts where attempt.phase == .uncertain {
					record(.uncertain, for: id)
				}
			}
		}

		private func unresolved(_ id: Int) -> Bool {
			session.additions[id] == .uncertain || session.exclusions[id] == .uncertain
		}

		private func record(_ outcome: Outcome, for id: Int) {
			if outcome == .uncertain {
				pendingAttempts[id] = session.additions.pending(id) ?? session.exclusions.pending(id) ?? pendingAttempts[id]
			} else {
				pendingAttempts[id] = nil
			}
			results[id] = outcome
			if outcome == .owned || outcome == .excluded { selected.removeAll { $0.id == id } }
		}

		// Snapshot the editable form synchronously at the tap, before scheduling any work.
		func confirm(_ action: Action, settings: MovieAdd.Model? = nil) -> (@MainActor () async -> Void)? {
			guard ready, let review, review.action == action, review.movies == actionable else { return nil }
			let snapshot: MovieAdd.Model?
			if action == .add {
				guard let settings, settings.session === session,
					let copy = settings.forSelection(settings.movie) else { return nil }
				snapshot = copy
			} else {
				snapshot = nil
			}
			return { await self.perform(review, settings: snapshot) }
		}

		func submit(_ action: Action, settings: MovieAdd.Model? = nil) async {
			await confirm(action, settings: settings)?()
		}

		private func perform(_ review: Review, settings: MovieAdd.Model?) async {
			guard ready, !Task.isCancelled, self.review?.id == review.id, review.movies == actionable else { return }
			busy = true
			problem = nil
			defer {
				busy = false
				if self.review?.id == review.id { self.review = nil }
			}
			do {
				for movie in review.movies {
					guard current, !Task.isCancelled else { return }
					let outcome = switch review.action {
					case .exclude: try await exclude(movie)
					case .add: try await add(movie, settings: settings)
					}
					guard current else { return }
					record(outcome, for: movie.id)
					if problem == .settings { break }
				}
				if !Task.isCancelled, problem == nil, !selected.isEmpty { problem = .partial }
			} catch {
				if current, !Task.isCancelled { problem = Problem(error) }
			}
		}

		private func add(_ movie: LookupMovie, settings: MovieAdd.Model?) async throws -> Outcome {
			let excluded = try await session.withClient { try await $0.excludedMovieIDs().contains(movie.id) }
			try Task.checkCancellation()
			guard current else { return .failed }
			if unresolved(movie.id) { return .uncertain }
			if excluded { return .excluded }
			guard let form = settings?.forSelection(movie) else { return .failed }
			await form.submit(respectingDiscoverExclusions: true)
			guard current else { return .failed }
			pendingAttempts[movie.id] = form.pendingAttempt
			if form.problem == .stale { problem = .settings }
			if form.problem == .excluded { return .excluded }
			return form.savedID != nil ? .owned : (form.uncertain ? .uncertain : .failed)
		}

		private func exclude(_ movie: LookupMovie) async throws -> Outcome {
			if unresolved(movie.id) { return .uncertain }
			let id = movie.id
			guard session.exclusions[id] == nil, session.additions[id] == nil,
				!session.edits.isRemoving(tmdbID: id) else { return .failed }
			let attempt = session.exclusions.reserve(id)
			defer { if current { session.exclusions.release(id, attempt: attempt) } }
			let excluded = try await session.withClient { try await $0.excludedMovieIDs().contains(id) }
			try Task.checkCancellation()
			guard current else { return .failed }
			if excluded { return .excluded }
			do {
				if try await session.withClient({ try await $0.libraryMovie(tmdbId: id) }) != nil { return .owned }
				guard current, !Task.isCancelled else { return .failed }
				try await session.withMutation { try await $0.excludeMovie(movie) }
				return .excluded
			} catch {
				guard current else { return .failed }
				if error is RadarrWriteError {
					pendingAttempts[id] = attempt
					session.exclusions.markUncertain(id, attempt: attempt)
				}
				if await confirmExclusion(id, attempt: attempt) { return .excluded }
				return attempt.phase == .uncertain ? .uncertain : .failed
			}
		}

		private func confirmExclusion(_ id: Int, attempt: Attempt) async -> Bool {
			let found = try? await session.withClient { try await $0.excludedMovieIDs().contains(id) }
			guard current, !Task.isCancelled, found == true,
				session.exclusions.attempts[id] === attempt else { return false }
			session.exclusions.release(id, attempt: attempt, confirmation: .excluded)
			return true
		}

		func checkPending() async {
			guard current, !busy else { return }
			busy = true
			defer { busy = false }
			for id in results.compactMap({ $0.value == .uncertain ? $0.key : nil }) {
				guard current, !Task.isCancelled else { return }
				if let attempt = session.exclusions.pending(id) {
					pendingAttempts[id] = attempt
					_ = await confirmExclusion(id, attempt: attempt)
				} else if let attempt = session.additions.pending(id) {
					pendingAttempts[id] = attempt
					let saved = try? await session.withClient { try await $0.libraryMovie(tmdbId: id) }
					if current, !Task.isCancelled, let saved {
						session.additions.release(id, attempt: attempt, confirmation: .owned(saved.id))
					}
				}
				guard current, !Task.isCancelled else { return }
				guard session.additions[id] == nil, session.exclusions[id] == nil else { continue }
				consumeConfirmation(for: id)
			}
			if current, !Task.isCancelled { problem = pending ? .uncertain : nil }
		}

		private func consumeConfirmation(for id: Int) {
			switch pendingAttempts[id]?.confirmation {
			case .owned: record(.owned, for: id)
			case .excluded: record(.excluded, for: id)
			case nil: break
			}
		}
	}
}

extension Discover.Model {
	enum Problem: VisualError, Identifiable {
		case unavailable, unsupported, partial, settings, uncertain
		var id: Self { self }
		var title: String { "Discover" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .unavailable: "Couldn’t check Radarr. Check the connection and try again."
			case .unsupported: "Check the Radarr version and access to Discover and exclusions."
			case .partial: "Some movies weren’t confirmed. Review the remaining selection before retrying."
			case .settings: "The folder, profile or tags changed. Refresh options and review the remaining movies."
			case .uncertain: "Radarr hasn’t confirmed all changes. Checking again won’t repeat them."
			}
		}
		init(_ error: any Error) {
			switch error as? RadarrError {
			case .http(404), .http(405), .unauthorized: self = .unsupported
			default: self = .unavailable
			}
		}
	}
}
