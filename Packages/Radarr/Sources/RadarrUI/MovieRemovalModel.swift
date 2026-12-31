import Common
import Foundation
import Observation
import RadarrAPI

extension MovieRemoval {
	@Observable @MainActor final class Model: Identifiable {
		struct Review: Equatable {
			let ids: Set<Int>
			let activity: RadarrSession.ActivityRevision?
			let deleteFiles, addImportExclusion: Bool
		}

		@ObservationIgnored private weak var edits: MovieEdits?
		private let sourceIsCurrent: @MainActor () -> Bool
		private(set) var rows: [MovieSummary]
		var selection: Set<Int> = []
		var deleteFiles = false
		var addImportExclusion = false
		private(set) var pending: Review?
		private(set) var submitted: Review?
		private var deletingFolders: [MovieSummary] = []

		func allowsImport(paths: some Collection<Data>) -> Bool {
			!(busy || uncertain) || MovieSummary.isolatedFromImports(deletingFolders, paths: paths)
		}
		func overlapsDeletion(_ source: ImportSourceReservation) -> Bool {
			guard busy || uncertain else { return false }
			return source.conflicts(with: .init(downloadID: nil, paths: deletingFolders.map(\.path)))
		}

		private(set) var busy = false
		private(set) var removed: Set<Int>?
		private(set) var remaining: [MovieSummary] = []
		private(set) var excluded: Set<Int>?
		var problem: Problem?

		init(library: Movies.Model, rows: [MovieSummary]) {
			edits = library.edits
			self.rows = rows
			let revision = library.revision
			sourceIsCurrent = { [weak library] in
				guard let library else { return false }
				return !library.failed && library.revision == revision
			}
		}

		init?(detail: MovieDetail.Model) {
			guard let movie = detail.movie.value?.summary, detail.movie.problem == nil else { return nil }
			edits = detail.edits
			rows = [movie]
			selection = [movie.id]
			let revision = detail.movie.revision
			sourceIsCurrent = { [weak detail] in
				guard let detail else { return false }
				return !detail.removed && detail.movie.problem == nil && detail.movie.revision == revision
			}
		}

		private var current: Bool {
			guard let edits else { return false }
			return edits.session?.edits === edits
		}
		var selected: [MovieSummary] { submitted == nil ? rows.filter { selection.contains($0.id) } : rows }
		var tmdbIDs: Set<Int> { Set(selected.compactMap(\.tmdbId)) }
		var uncertain: Bool {
			guard let submitted else { return false }
			return removed != submitted.ids || (submitted.addImportExclusion && excluded != tmdbIDs)
		}
		private var choices: Review {
			Review(
				ids: selection, activity: edits?.session?.activityRevision,
				deleteFiles: deleteFiles, addImportExclusion: addImportExclusion)
		}
		var missingDeletionPath: Bool { deleteFiles && selected.contains { !$0.hasRemovalPath } }
		var ready: Bool {
			guard current, sourceIsCurrent(), let edits, let session = edits.session,
				edits.removal == nil || edits.removal === self, edits.saving.isDisjoint(with: selection),
				!selection.contains(where: { session.commands.blocksMovieEdit(for: $0) }),
				selection.allSatisfy({ edits.pending[$0] == nil && (!deleteFiles || !edits.locationUnverified($0)) }),
				!selection.isEmpty, selected.count == selection.count, tmdbIDs.count == selection.count, !missingDeletionPath
			else { return false }
			if deleteFiles, !MovieSummary.isolatedFromImports(selected, paths: session.libraryImports.keys) { return false }
			if deleteFiles {
				let trees = ImportSourceReservation(downloadID: nil, paths: selected.map(\.path))
				if session.commands.importSourceBusy(trees) || edits.overlapsMove(trees) { return false }
				if edits.creatingRoots.values.contains(where: trees.conflicts) { return false }
			}
			return tmdbIDs.allSatisfy {
				$0 > 0 && Int32(exactly: $0) != nil && !session.hasPendingAddition($0) && session.exclusions[$0] == nil
			}
		}

		func review() {
			guard !busy, submitted == nil, ready else { return }
			pending = choices
		}

		func cancel() {
			guard !busy else { return }
			pending = nil
		}

		func dismissResult() {
			guard !busy, edits?.removal === self else { return }
			edits?.removal = nil
		}

		func confirm() async {
			guard !busy, submitted == nil, let pending, !Task.isCancelled else { return }
			self.pending = nil
			guard ready, choices == pending, let edits, let session = edits.session else {
				problem = .stale
				return
			}
			busy = true
			problem = nil
			deletingFolders = pending.deleteFiles ? selected : []
			edits.removal = self
			defer {
				busy = false
				if submitted == nil, edits.removal === self { edits.removal = nil }
			}
			do {
				let isCurrent: @MainActor @Sendable () -> Bool = { self.ready && self.choices == pending }
				try await session.withMutation(activity: pending.activity, isCurrent: isCurrent) { client in
					try await client.removeMovies(
						pending.ids, deleteFiles: pending.deleteFiles, addImportExclusion: pending.addImportExclusion
					) { fresh in
						try await self.validate(pending, against: fresh)
					}
				}
			} catch RadarrError.validation where pending.deleteFiles {
				if current, !Task.isCancelled { problem = .unsafeFolder }
				return
			} catch is StaleReview {
				if current, !Task.isCancelled { problem = .stale }
				return
			} catch is RadarrWriteError {
				// An interrupted DELETE can still have removed some or all of the selection.
			} catch {
				if current, !Task.isCancelled { problem = Problem(error) }
				return
			}
			guard current else { return }
			// Even an unsuccessful library read cannot rule out a partial deletion.
			for id in pending.ids { edits.invalidateDisk(id) }
			rows = rows.filter { pending.ids.contains($0.id) }
			submitted = pending
			await reconcile(session, request: pending)
		}

		private struct StaleReview: Error {}

		private func validate(_ review: Review, against fresh: [MovieSummary]) throws {
			guard ready, choices == review, matches(fresh) else { throw StaleReview() }
		}

		private func matches(_ fresh: [MovieSummary]) -> Bool {
			let targets = tmdbIDs
			let matches = fresh.filter { targets.contains($0.tmdbId ?? 0) }
			guard matches.count == selection.count else { return false }
			let byID = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
			return selected.allSatisfy { movie in
				guard let server = byID[movie.id] else { return false }
				return movie.matchesRemovalTarget(server)
			}
		}

		func check() async {
			guard current, !busy, edits?.removal === self, let submitted, let session = edits?.session else { return }
			busy = true
			defer { busy = false }
			await reconcile(session, request: submitted)
		}

		private func reconcile(_ session: RadarrSession, request: Review) async {
			// Only the unfiltered library can establish absence. Never infer disk deletion.
			removed = nil
			excluded = nil
			let activity = session.activityRevision
			let fresh = try? await session.withClient { try await $0.movies() }
			guard current, activity == session.activityRevision, !Task.isCancelled else { return }
			if let fresh {
				// Destinations follow Radarr IDs, but an import list can restore a film under a new ID.
				let known = request.ids.union(remaining.map(\.id))
				let missing = known.subtracting(fresh.map(\.id))
				let targets = tmdbIDs
				remaining = fresh.filter { request.ids.contains($0.id) || targets.contains($0.tmdbId ?? 0) }
				let present = Set(remaining.compactMap(\.tmdbId))
				removed = Set(rows.filter { missing.contains($0.id) && !present.contains($0.tmdbId ?? 0) }.map(\.id))
				edits?.invalidateRemoved(missing, replacements: remaining.filter { !request.ids.contains($0.id) })
			}
			guard current, request.addImportExclusion, !Task.isCancelled else { return }
			let ids = try? await session.withClient { try await $0.excludedMovieIDs() }
			guard current, activity == session.activityRevision, !Task.isCancelled else { return }
			excluded = ids?.intersection(tmdbIDs)
		}
	}
}

extension MovieRemoval.Model {
	enum Problem: VisualError, Identifiable {
		case stale, unsupported, unavailable, unsafeFolder
		var id: Self { self }
		var title: String { "Movie removal" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .stale: "The selection changed. Nothing was sent. Refresh the library and review again."
			case .unsafeFolder: "Couldn’t verify separate movie folders. Keep files or check the folders in Radarr."
			case .unsupported: "Check your Radarr version and permission to remove movies."
			case .unavailable: "Couldn’t remove movies. Check the connection and review the library again."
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
