import Common
import Foundation
import Observation
import RadarrAPI

extension MovieAdd {
	@Observable @MainActor final class Model {
		let session: RadarrSession
		let movie: LookupMovie
		private let generation: UUID
		private(set) var choices: MovieAddChoices?
		private(set) var savedID: Int?
		private(set) var busy = false
		var problem: Problem?
		var root: RootFolders.Choice?
		var profile: MovieAddChoices.Profile?
		var tags: Set<MovieAddChoices.Tag> = []
		var monitor = MovieMonitor.movieOnly
		var availability = MovieAvailability.released
		var search = false

		init(session: RadarrSession, movie: LookupMovie) {
			self.session = session
			self.movie = movie
			generation = session.generation
		}

		var uncertain: Bool { session.additions[movie.tmdbId] == .uncertain }
		var submitting: Bool { session.additions[movie.tmdbId] == .submitting }
		var folder: RootFolder? { root.flatMap { session.rootFolders.resolve($0) } }
		private var current: Bool { session.generation == generation && savedID == nil }
		var canAdd: Bool {
			settingsReady && !session.hasPendingAddition(movie.id) && session.exclusions[movie.id] == nil
				&& !session.edits.isRemoving(tmdbID: movie.tmdbId)
		}
		var settingsReady: Bool {
			guard current, !busy, folder != nil, let choices, let profile else { return false }
			return choices.profiles.contains(profile) && tags.isSubset(of: choices.tags)
				&& (monitor != .movieAndCollection || movie.hasCollection)
		}

		func load() async {
			guard current, !busy, !submitting, !uncertain else { return }
			busy = true
			defer { busy = false }
			problem = nil
			do {
				let fresh = try await session.withClient { try await $0.movieAddChoices() }
				guard current, !Task.isCancelled else { return }
				apply(fresh)
			} catch {
				guard current, !Task.isCancelled else { return }
				choices = nil
				problem = Problem(error)
			}
		}

		private func apply(_ fresh: MovieAddChoices) {
			choices = fresh
			if let profile, !fresh.profiles.contains(profile) {
				self.profile = nil
				problem = .stale
			}
			if !tags.isSubset(of: fresh.tags) {
				tags.formIntersection(fresh.tags)
				// Require a fresh choice rather than silently dropping a tag.
				profile = nil
				problem = .stale
			}
		}

		/// Copy only the reviewed settings. Each title still reserves its own identity and runs full preflight.
		func forSelection(_ pick: LookupMovie) -> Model? {
			guard settingsReady, monitor != .movieAndCollection else { return nil }
			let form = Model(session: session, movie: pick)
			form.choices = choices
			form.root = root
			form.profile = profile
			form.tags = tags
			form.monitor = monitor
			form.availability = availability
			form.search = search
			return form
		}

		func submit(respectingDiscoverExclusions: Bool = false) async {
			guard canAdd, let root, let profile else { return }
			busy = true
			problem = nil
			let id = movie.tmdbId
			// Reserve before the first suspension so two open forms cannot both pass preflight.
			session.additions[id] = .submitting
			defer {
				busy = false
				if generation == session.generation, submitting { session.additions[id] = nil }
			}
			do {
				if let existing = try await session.withClient({ try await $0.libraryMovie(tmdbId: id) }) {
					if current { savedID = existing.id }
					return
				}
				guard current, !Task.isCancelled else { return }
				let fresh = try await session.withClient { try await $0.movieAddChoices() }
				guard current, !Task.isCancelled else { return }
				apply(fresh)
				guard problem == nil else { return }
				let validated = await session.rootFolders.validate(root)
				guard current, !Task.isCancelled else { return }
				if validated != nil, respectingDiscoverExclusions {
					let excluded = try await session.withClient { try await $0.excludedMovieIDs().contains(id) }
					guard current, !Task.isCancelled else { return }
					if excluded {
						problem = .excluded
						return
					}
				}
				guard let validated, session.rootFolders.resolve(root) != nil else {
					self.root = nil
					problem = .stale
					return
				}
				await write(validated, profile: profile.id)
			} catch {
				if current, !Task.isCancelled { problem = Problem(error) }
			}
		}

		private func write(_ folder: RootFolder, profile: Int) async {
			let id = movie.tmdbId
			let options = MovieAddOptions(availability: availability, monitor: monitor, searchForMovie: search)
			let ids = Set(tags.map(\.id))
			do {
				let saved = try await session.withMutation { [movie] client in
					try await client.addMovie(movie, root: folder, profile: profile, tags: ids, options: options)
				}
				guard current else { return }
				savedID = saved.id
			} catch {
				guard current else { return }
				let ambiguous = error is RadarrWriteError
				if ambiguous { session.additions[id] = .uncertain }
				// A duplicate can arrive between the existence check and Radarr's validator.
				if ambiguous || error as? RadarrError == .validation || error as? RadarrError == .http(409) {
					await reconcile()
				} else if !Task.isCancelled { problem = Problem(error) }
			}
		}

		func checkLibrary() async {
			guard current, !busy, uncertain else { return }
			busy = true
			defer { busy = false }
			await reconcile()
		}

		private func reconcile() async {
			let id = movie.tmdbId
			let saved = try? await session.withClient { try await $0.libraryMovie(tmdbId: id) }
			guard current else { return }
			if let saved, session.reconcileAddition(id, path: saved.path) {
				problem = nil
				savedID = saved.id
			} else {
				problem = uncertain ? .uncertain : .rejected
			}
		}
	}
}

extension MovieAdd.Model {
	enum Problem: VisualError, Identifiable {
		case unavailable, unsupported, stale, excluded, rejected, uncertain
		var id: Self { self }
		var title: String { "Add Movie" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .unavailable: "Check the connection and refresh the options."
			case .unsupported: "Check your Radarr version and access to movie settings."
			case .stale: "The folder, profile or tags changed. Review your choices before adding."
			case .excluded: "This movie is now excluded from Discover."
			case .rejected: "Radarr rejected this movie. Check the library and your settings."
			case .uncertain: "Radarr may have added the movie. Check the library without submitting again."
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
