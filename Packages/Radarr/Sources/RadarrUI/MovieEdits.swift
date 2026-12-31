import Common
import Foundation
import Observation
import RadarrAPI

/// One writer per movie across destinations, scoped to a single connection generation.
@Observable @MainActor final class MovieEdits {
	enum Problem: VisualError {
		case rejected, conflict, uncertain, unavailable
		case moving, reverted, unsupported
		var title: String { "Movie settings" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .rejected: "Radarr rejected this change. Check the current settings before trying again."
			case .conflict: "Settings changed or the folder conflicts with existing files. Check the movie and destination."
			case .moving: "Move not confirmed. Showing the previous file until Radarr verifies the new location."
			case .reverted: "Radarr still reports the original path. The move may have failed. Check again before editing."
			case .unsupported: "Radarr didn’t provide supported settings for this movie."
			case .uncertain: "Radarr may have saved the change. Check its current settings before trying again."
			case .unavailable: "Couldn’t load the current settings. The displayed values may be out of date."
			}
		}
	}

	@ObservationIgnored private(set) weak var session: RadarrSession?
	var removal: MovieRemoval.Model?
	// Root editors share this generation, including while a lost reply awaits reconciliation.
	var creatingRoots: [UUID: ImportSourceReservation] = [:]
	struct RootUse {
		let id: Int
		let tree: ImportSourceReservation

		func conflicts(with other: RootUse) -> Bool {
			id == other.id || tree.conflicts(with: other.tree)
		}
	}

	var removingRoots: [UUID: RootUse] = [:]
	var removedRootIDs = Set<Int>()
	// Key by movie, not path: different reviews may race for the same folder during preflight.
	var importingRoots: [Int: RootUse] = [:]

	func allowsRootRemoval(_ root: RootUse) -> Bool {
		guard let session, !importingRoots.values.contains(where: { root.conflicts(with: $0) }) else { return false }
		let paths = session.libraryImports.keys.map { String(data: $0, encoding: .utf8) }
		return !root.tree.conflicts(with: .init(downloadID: nil, paths: paths))
	}

	func allowsLibraryImport(_ root: RootUse) -> Bool {
		!removedRootIDs.contains(root.id) && !removingRoots.values.contains { root.conflicts(with: $0) }
	}

	func releaseRootChange(_ scope: UUID) {
		creatingRoots[scope] = nil
		removingRoots[scope] = nil
	}

	private let lists = NSHashTable<Movies.Model>.weakObjects()
	private let details = NSHashTable<MovieDetail.Model>.weakObjects()
	private(set) var saving: Set<Int> = []
	private(set) var fileRevision = UUID()
	// Local writes can change disk evidence without a socket event, even when the reply is lost.
	private(set) var diskRevisions: [Int: UUID] = [:]

	func invalidateDisk(_ id: Int) { diskRevisions[id] = UUID() }

	func canManageFiles(_ id: Int, importing owner: UUID? = nil) -> Bool {
		session?.edits === self && !saving.contains(id) && removal?.selection.contains(id) != true
			&& session?.commands.importPending(for: id, excluding: owner) != true
			&& session?.commands.pendingMaintenance(for: id) == nil
			&& pending[id] == nil && problems[id] == nil && !locationUnverified(id)
	}

	// A check from an older review must never release a newer deletion's paths.
	private var deletingFiles: [UUID: ImportSourceReservation] = [:]

	func overlapsFileDeletion(_ source: ImportSourceReservation) -> Bool {
		deletingFiles.values.contains(where: source.conflicts)
	}

	func reserveFiles(_ id: Int, deleting paths: [String] = [], owner: UUID? = nil) -> Bool {
		guard canManageFiles(id) else { return false }
		if !paths.isEmpty {
			let source = ImportSourceReservation(downloadID: nil, paths: paths)
			guard let owner, session?.commands.sourceBusy(source) == false else { return false }
			deletingFiles[owner] = source
		}
		return saving.insert(id).inserted
	}

	func retainFileDeletion(_ owner: UUID, unresolved paths: [String]) {
		guard deletingFiles[owner] != nil else { return }
		deletingFiles[owner] = paths.isEmpty ? nil : ImportSourceReservation(downloadID: nil, paths: paths)
	}

	func releaseFiles(_ id: Int) { saving.remove(id) }

	func reconcileFiles(_ id: Int, movie: MovieDetails?, files: [MovieFile]?, deletion: Bool) {
		guard session?.edits === self else { return }
		invalidateDisk(id)
		if let movie { apply(movie) }
		for detail in details.allObjects where detail.id == id {
			if let files { detail.files.apply(files) } else { detail.files.retry = UUID() }
			if deletion { detail.extras.discardAndRetry() }
			if movie == nil { detail.movie.retry = UUID() }
		}
		fileRevision = UUID()
	}
	private(set) var problems: [Int: Problem] = [:]
	private(set) var pending: [Int: MovieSettings.Review] = [:]
	// Only the pending review can finish its own result, never a later unrelated GET.
	@ObservationIgnored private var tracking: [Int: BulkResult] = [:]

	@Observable @MainActor final class BulkResult {
		enum Outcome { case pending, confirmed, locationUnverified, stopped }
		fileprivate(set) var outcomes: [Int: Outcome] = [:]
		var submitted: Bool { !outcomes.isEmpty }
	}
	// Movie and moviefile both synthesize paths from the library record. A refresh
	// after a path-only edit cannot establish where the file actually resides.
	private var unverifiedLocations: Set<Int> = []

	func locationUnverified(_ id: Int) -> Bool {
		unverifiedLocations.contains(id) || pending[id]?.changesPath == true
	}

	var unverifiedMovieIDs: Set<Int> {
		unverifiedLocations.union(pending.keys.filter { locationUnverified($0) })
	}

	init(session: RadarrSession) { self.session = session }

	func observe(_ list: Movies.Model) { lists.add(list) }
	func observe(_ detail: MovieDetail.Model) { details.add(detail) }

	func reserveCollectionMovies(_ ids: Set<Int>) -> Bool {
		guard session?.edits === self, saving.isDisjoint(with: ids),
			ids.allSatisfy({ canEdit($0) && pending[$0] == nil && problems[$0] == nil }) else { return false }
		saving.formUnion(ids)
		return true
	}

	func releaseCollectionMovies(_ ids: Set<Int>) { saving.subtract(ids) }

	func canEdit(_ id: Int) -> Bool {
		!saving.contains(id) && removal?.selection.contains(id) != true
			&& session?.commands.blocksMovieEdit(for: id) != true
	}

	func isRemoving(tmdbID: Int) -> Bool {
		guard let removal, removal.busy || removal.uncertain else { return false }
		return removal.tmdbIDs.contains(tmdbID)
	}

	func invalidateRemoved(_ ids: Set<Int>, replacements: [MovieSummary]) {
		guard !ids.isEmpty || !replacements.isEmpty else { return }
		for id in ids {
			invalidateDisk(id)
			problems[id] = nil
		}
		for list in lists.allObjects { list.invalidateRemoved(ids, replacements: replacements) }
		for detail in details.allObjects where ids.contains(detail.id) { detail.invalidateRemoved() }
	}

	func save(_ id: Int, change: MovieMonitoringChange) async {
		guard pending[id] == nil else { return }
		guard let session, session.edits === self, !Task.isCancelled, canEdit(id) else { return }
		saving.insert(id)
		defer { saving.remove(id) }
		guard problems[id] != .uncertain else { return }
		problems[id] = nil
		let activity = session.activityRevision
		do {
			let result = try await session.withMutation(activity: activity) {
				try await $0.updateMovie(id, change: change)
			}
			guard session.edits === self else { return }
			guard activity == session.activityRevision, !Task.isCancelled else {
				problems[id] = .uncertain
				return
			}
			apply(result)
		} catch let conflict as MovieEditConflict {
			guard session.edits === self else { return }
			problems[id] = .conflict
			guard activity == session.activityRevision, !Task.isCancelled else { return }
			apply(conflict.current)
		} catch {
			guard session.edits === self else { return }
			let uncertain = error is RadarrWriteError
			switch error as? RadarrError {
			case .http(409): problems[id] = .conflict
			case .validation, .unauthorized, .http: problems[id] = .rejected
			default: problems[id] = uncertain ? .uncertain : .unavailable
			}
			// A failed or lost response permits only a read, never another PUT.
			guard activity == session.activityRevision, !Task.isCancelled else { return }
			if let fresh = try? await session.withClient({ try await $0.movie(id) }),
				session.edits === self, activity == session.activityRevision, !Task.isCancelled {
				apply(fresh)
				if uncertain && change.matches(fresh.summary) { problems[id] = nil }
			}
		}
	}

	func check(_ id: Int) async {
		guard let session, session.edits === self, !Task.isCancelled, canEdit(id) else { return }
		saving.insert(id)
		defer { saving.remove(id) }
		if let review = pending[id] {
			await reconcile(review, session: session)
			return
		}
		do {
			let activity = session.activityRevision
			let result = try await session.withClient { try await $0.movie(id) }
			guard session.edits === self, activity == session.activityRevision, !Task.isCancelled else { return }
			apply(result)
			problems[id] = nil
		} catch {
			if session.edits === self, problems[id] != .uncertain { problems[id] = .unavailable }
		}
	}

	// Reserve every changed destination, plus the source tree only when moving files.
	func overlapsMove(_ source: ImportSourceReservation) -> Bool {
		overlapsMove(source, excluding: nil)
	}

	private func reservedTrees(_ entry: MovieSettings.Review) -> ImportSourceReservation? {
		guard entry.changesPath else { return nil }
		let paths = entry.draft.move ? [entry.original.path, entry.path] : [entry.path]
		return ImportSourceReservation(downloadID: nil, paths: paths)
	}

	private func overlapsMove(_ source: ImportSourceReservation, excluding owner: Int?) -> Bool {
		pending.values.contains { entry in
			guard entry.id != owner, let trees = reservedTrees(entry) else { return false }
			return source.conflicts(with: trees)
		}
	}

	func overlapsPhysicalMove(_ tree: ImportSourceReservation) -> Bool {
		pending.values.contains { entry in
			guard entry.draft.move, let trees = reservedTrees(entry) else { return false }
			return tree.conflicts(with: trees)
		}
	}

	private func allowsMove(_ entry: MovieSettings.Review) -> Bool {
		guard let trees = reservedTrees(entry) else { return true }
		guard let session else { return false }
		if entry.draft.move, creatingRoots.values.contains(where: { trees.conflicts(with: $0) }) { return false }
		// The ID guard owns this entry; other IDs (including bulk siblings) still reserve their paths.
		guard !overlapsMove(trees, excluding: entry.id) else { return false }
		let imports = session.libraryImports.keys.map { String(data: $0, encoding: .utf8) }
		if trees.conflicts(with: .init(downloadID: nil, paths: imports)) { return false }
		if removal?.overlapsDeletion(trees) == true { return false }
		return !session.commands.importSourceBusy(trees)
	}

	@discardableResult func submit(_ review: MovieSettings.Review) async -> Bool {
		let id = review.id
		guard let session, session.edits === self, !Task.isCancelled, problems[id] == nil,
			pending[id] == nil, canEdit(id), allowsMove(review) else { return false }
		saving.insert(id)
		defer { saving.remove(id) }
		pending[id] = review
		do {
			try await session.withMutation(activity: session.activityRevision, isCurrent: {
				self.allowsMove(review)
			}, { try await $0.saveSettings(review) })
		} catch is RadarrWriteError {
			// A lost response is not permission to repeat a PUT.
		} catch {
			guard session.edits === self else { return false }
			pending[id] = nil
			if let conflict = error as? MovieEditConflict {
				apply(conflict.current)
				problems[id] = .conflict
			} else {
				switch error as? RadarrError {
				case .http(409): problems[id] = .conflict
				case .validation, .unauthorized, .http: problems[id] = .rejected
				default: problems[id] = .unavailable
				}
			}
			return false
		}
		guard session.edits === self else { return false }
		if review.changesPath { invalidateDisk(id) }
		return await reconcile(review, session: session)
	}

	@discardableResult func submitBulk(_ review: BulkMovieEdit.Review) async -> BulkResult {
		let result = BulkResult()
		let ids = Set(review.entries.map(\.id))
		guard let session, session.edits === self, session.generation == review.context.generation,
			!Task.isCancelled, !ids.isEmpty, ids.count == review.entries.count,
			review.entries.allSatisfy({ allowsMove($0) }),
			ids.allSatisfy({ canEdit($0) && pending[$0] == nil && problems[$0] == nil })
		else { return result }
		saving.formUnion(ids)
		defer { saving.subtract(ids) }
		// Reject colliding siblings before preflight, not just at write authorization.
		for entry in review.entries {
			guard allowsMove(entry) else {
				for id in ids { pending[id] = nil }
				return result
			}
			pending[entry.id] = entry
		}
		do {
			try await session.withMutation(activity: session.activityRevision, isCurrent: {
				review.entries.allSatisfy { self.allowsMove($0) }
			}, { try await $0.saveBulk(review) })
		} catch is RadarrWriteError {
			// An incomplete response may still represent a partial change.
		} catch {
			guard session.edits === self else { return result }
			for id in ids {
				pending[id] = nil
				problems[id] = error is MovieEditConflict || error as? RadarrError == .validation ? .conflict : .unavailable
			}
			return result
		}
		guard session.edits === self else { return result }
		for entry in review.entries {
			if entry.changesPath { invalidateDisk(entry.id) }
			result.outcomes[entry.id] = .pending
			tracking[entry.id] = result
			problems[entry.id] = entry.draft.move ? .moving : .uncertain
		}
		let activity = session.activityRevision
		for entry in review.entries {
			guard session.edits === self, !Task.isCancelled, activity == session.activityRevision else { break }
			await reconcile(entry, session: session)
		}
		return result
	}

	@discardableResult private func reconcile(_ review: MovieSettings.Review, session: RadarrSession) async -> Bool {
		let id = review.id
		problems[id] = review.draft.move ? .moving : .uncertain
		do {
			let activity = session.activityRevision
			let disk = diskRevisions[id]
			let (movie, files, confirmed) = try await session.withClient { client in
				let movie = try await client.movie(id)
				let files = try await client.movieFiles(id)
				let confirmed = try await client.confirmsSettings(review, movie: movie, files: files)
				return (movie, files, confirmed)
			}
			guard !Task.isCancelled, activity == session.activityRevision, disk == diskRevisions[id] else { return false }
			guard session.edits === self, movie.summary.tmdbId == review.original.movie.summary.tmdbId else { return false }
			apply(movie)
			guard confirmed else {
				if review.draft.move, movie.metadata.path == review.original.path { problems[id] = .reverted }
				return false
			}
			if review.draft.move { unverifiedLocations.remove(id) }
			if review.changesPath && !review.draft.move {
				unverifiedLocations.insert(id)
			} else {
				for detail in details.allObjects where detail.id == id { detail.files.apply(files) }
			}
			pending[id] = nil
			tracking.removeValue(forKey: id)?.outcomes[id] = locationUnverified(id) ? .locationUnverified : .confirmed
			problems[id] = nil
			return true
		} catch {
			// Keep the original file and a read-only retry across navigation.
			return false
		}
	}

	func stopChecking(_ id: Int) {
		guard !saving.contains(id), let review = pending[id] else { return }
		if review.changesPath { unverifiedLocations.insert(id) }
		tracking.removeValue(forKey: id)?.outcomes[id] = .stopped
		pending[id] = nil
		problems[id] = .uncertain
	}

	private func apply(_ result: MovieDetails) {
		for list in lists.allObjects { list.apply(result.summary) }
		for detail in details.allObjects where detail.id == result.summary.id {
			detail.movie.apply(result)
		}
	}
}
