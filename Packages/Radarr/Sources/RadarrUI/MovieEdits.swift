import Common
import Foundation
import Observation
import RadarrAPI

/// One writer per movie across destinations, scoped to a single connection generation.
@Observable @MainActor final class MovieEdits {
	enum Problem: VisualError {
		case rejected, conflict, uncertain, unavailable
		var title: String { "Movie settings" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .rejected: "Radarr rejected this change. Check the current settings before trying again."
			case .conflict: "The settings changed elsewhere. Review the current values."
			case .uncertain: "Radarr may have saved the change. Check its current settings before trying again."
			case .unavailable: "Couldn’t load the current settings. The displayed values may be out of date."
			}
		}
	}

	@ObservationIgnored private weak var session: RadarrSession?
	private let lists = NSHashTable<Movies.Model>.weakObjects()
	private let details = NSHashTable<MovieDetail.Model>.weakObjects()
	private(set) var saving: Set<Int> = []
	// Local writes can change disk evidence without a socket event, even when the reply is lost.
	private(set) var diskRevisions: [Int: UUID] = [:]

	func invalidateDisk(_ id: Int) { diskRevisions[id] = UUID() }

	func canManageFiles(_ id: Int, importing owner: UUID? = nil) -> Bool {
		session?.edits === self && !saving.contains(id) && problems[id] == nil
			&& session?.commands.importPending(for: id, excluding: owner) != true
	}

	private(set) var problems: [Int: Problem] = [:]

	init(session: RadarrSession) { self.session = session }

	func observe(_ list: Movies.Model) { lists.add(list) }
	func observe(_ detail: MovieDetail.Model) { details.add(detail) }

	func reserveCollectionMovies(_ ids: Set<Int>) -> Bool {
		guard session?.edits === self, saving.isDisjoint(with: ids),
			ids.allSatisfy({ problems[$0] != .uncertain
				&& session?.commands.importPending(for: $0) != true }) else { return false }
		saving.formUnion(ids)
		return true
	}

	func releaseCollectionMovies(_ ids: Set<Int>) { saving.subtract(ids) }

	func save(_ id: Int, change: MovieMonitoringChange) async {
		guard let session, session.edits === self, !Task.isCancelled,
			!session.commands.importPending(for: id), saving.insert(id).inserted else { return }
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
		guard let session, session.edits === self, !Task.isCancelled,
			!session.commands.importPending(for: id), saving.insert(id).inserted else { return }
		defer { saving.remove(id) }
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

	private func apply(_ result: MovieDetails) {
		for list in lists.allObjects { list.apply(result.summary) }
		for detail in details.allObjects where detail.id == result.summary.id {
			detail.movie.apply(result)
		}
	}
}
