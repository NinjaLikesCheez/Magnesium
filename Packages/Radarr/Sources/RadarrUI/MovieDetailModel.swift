import Foundation
import Observation
import RadarrAPI

extension MovieDetail {
	/// Each read owns its last good value, retry trigger and in-flight identity.
	@Observable @MainActor final class Part<Value: Sendable> {
		private let session: RadarrSession
		private let generation: UUID
		private let fetch: @Sendable (RadarrClient) async throws -> Value
		private var token: UUID?
		var loading: Bool { token != nil }
		private var latestStart: ContinuousClock.Instant?
		private var invalidated = false
		private(set) var value: Value?
		private(set) var problem: ConnectionForm.Model.Problem?
		private(set) var notFound = false
		private(set) var revision = UUID()
		private(set) var snapshotDate: ContinuousClock.Instant?
		var retry: UUID?

		init(_ session: RadarrSession, fetch: @escaping @Sendable (RadarrClient) async throws -> Value) {
			self.session = session
			generation = session.generation
			self.fetch = fetch
		}

		func load(started: ContinuousClock.Instant = .now) async {
			guard !invalidated, generation == session.generation, !Task.isCancelled else { return }
			if let latestStart, started < latestStart { return }
			latestStart = started
			let trigger = retry
			let request = UUID()
			token = request
			defer {
				if token == request {
					token = nil
					if retry == trigger { retry = nil }
				}
			}
			do {
				let fresh = try await session.withClient(fetch)
				guard token == request, generation == session.generation, !Task.isCancelled else { return }
				value = fresh
				snapshotDate = started
				revision = request
				problem = nil
				notFound = false
			} catch {
				guard token == request, generation == session.generation, !Task.isCancelled else { return }
				notFound = error as? RadarrError == .http(404)
				problem = ConnectionForm.Model.Problem(error)
			}
		}

		func apply(_ fresh: Value) {
			guard !invalidated, generation == session.generation else { return }
			token = nil
			retry = nil
			latestStart = .now
			snapshotDate = latestStart
			value = fresh
			revision = UUID()
			problem = nil
			notFound = false
		}

		func discardAndRetry() {
			guard !invalidated, generation == session.generation else { return }
			clearSnapshot()
			latestStart = .now
			notFound = false
			revision = UUID()
			retry = UUID()
		}

		func invalidate(removed: Bool = false) {
			if removed { notFound = true }
			invalidated = true
			clearSnapshot()
		}

		private func clearSnapshot() {
			token = nil
			value = nil
			snapshotDate = nil
			problem = nil
		}
	}

	struct FileSnapshot {
		let present: Bool?
		let rows: [MovieFile]?
		var showingCachedFiles = false
	}

	@MainActor final class Model {
		let id: Int
		let edits: MovieEdits
		private let commands: CommandJobs
		var search: AutomaticSearch? {
			guard !removed else { return nil }
			return AutomaticSearch(.movies([id]), commands: commands, movies: [movie.value?.summary].compactMap { $0 })
		}

		let movie: Part<MovieDetails>
		let files: Part<[MovieFile]>
		let extras: Part<[MovieExtra]>
		let credits: Part<[MovieCredit]>
		var removed: Bool { movie.notFound }

		init(id: Int, session: RadarrSession) {
			self.id = id
			edits = session.edits
			commands = session.commands
			movie = Part(session) { try await $0.movie(id) }
			files = Part(session) { try await $0.movieFiles(id) }
			extras = Part(session) { try await $0.extraFiles(id) }
			credits = Part(session) { try await $0.credits(id) }
			edits.observe(self)
		}

		// Compare successful reads by request start, not arrival. The dedicated endpoint
		// wins within a refresh; a failure never advances its cached snapshot's date.
		var fileSnapshot: FileSnapshot {
			if let review = edits.pending[id], review.draft.move, let file = review.original.movie.metadata.movieFile {
				return FileSnapshot(present: nil, rows: [file], showingCachedFiles: true)
			}
			if edits.locationUnverified(id) {
				return FileSnapshot(present: nil, rows: nil)
			}
			if let details = movie.value, let date = movie.snapshotDate,
				files.snapshotDate.map({ $0 < date }) ?? true, let present = details.summary.filePresent {
				let rows: [MovieFile]? = present ? details.metadata.movieFile.map { [$0] } : []
				return FileSnapshot(
					present: present, rows: rows, showingCachedFiles: rows != nil && movie.problem != nil && files.problem != nil
				)
			}
			let rows = files.value
			return FileSnapshot(
				present: rows.map { !$0.isEmpty }, rows: rows, showingCachedFiles: rows != nil && files.problem != nil
			)
		}

		func loadMovie(started: ContinuousClock.Instant = .now) async {
			await movie.load(started: started)
			// A secondary 404 is local to that section. Only the movie can confirm removal.
			if removed { invalidateRemoved() }
		}

		func invalidateRemoved() {
			movie.invalidate(removed: true)
			files.invalidate()
			extras.invalidate()
			credits.invalidate()
		}

		var liveRefreshBlocked: Bool {
			edits.saving.contains(id) || movie.loading || files.loading || credits.loading || extras.loading
		}

		func refreshVisible() async {
			guard !edits.saving.contains(id), !removed else { return }
			await refresh()
		}

		func refresh() async {
			let started = ContinuousClock.now
			async let metadata: Void = loadMovie(started: started)
			async let disk: Void = files.load(started: started)
			async let people: Void = credits.load(started: started)
			async let additional: Void = extras.load(started: started)
			_ = await (metadata, disk, people, additional)
		}
	}
}
