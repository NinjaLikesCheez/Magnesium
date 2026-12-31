import Foundation
import Observation
import RadarrAPI

private extension QueueAction {
	var reportsFailure: Bool {
		guard case .remove(let removal) = self else { return false }
		return removal.block != .none
	}
}

extension QueueItem {
	var pendingRelease: Bool { status == "delay" || status == "downloadClientUnavailable" }

	func supports(_ action: QueueAction) -> Bool {
		guard id > 0, Int32(exactly: id) != nil else { return false }
		if pendingRelease {
			guard matchedID != nil, downloadId?.isEmpty != false else { return false }
			if case .remove(let removal) = action { return removal.client == .keep && removal.block != .replace }
			return true
		}
		guard case .remove(let removal) = action,
			["queued", "paused", "downloading", "completed", "failed", "warning"].contains(status ?? ""),
			downloadId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
			removal.client != .category || downloadClientHasPostImportCategory == true else { return false }
		// Ignoring a download or marking it failed requires a movie match.
		return matchedID != nil || (removal.client != .keep && removal.block == .none)
	}

	func sameEntry(as row: QueueItem) -> Bool {
		id == row.id && movieId == row.movieId && matchedID == row.matchedID && added == row.added
			&& downloadId == row.downloadId && downloadClient == row.downloadClient && title == row.title
			&& outputPath.map { Data($0.utf8) } == row.outputPath.map { Data($0.utf8) }
			&& indexer == row.indexer && status == row.status && trackedDownloadState == row.trackedDownloadState
	}
}

/// One immutable selection source and at most one write per presentation.
@Observable @MainActor final class QueueReview: Identifiable {
	enum Result: String {
		case ineligible = "Skipped — unavailable for this action"
		case stale = "Skipped — changed or missing"
		case notSent = "Not sent"
		case busy = "Not sent — a download or import operation is unresolved"
		case unknown = "Queue status unknown"
		case absent = "No longer shown in the queue"
		case present = "Still in the queue"
		case changed = "Queue entry changed"
	}
	enum Reply: String {
		case none = "No request sent"
		case accepted = "Radarr accepted the request"
		case uncertain = "Some or all changes may have taken effect"
		case unsupported = "Action unavailable on this server"
		case rejected = "Radarr declined the request"
	}

	let queue: MovieQueue.Model
	let rows: [QueueItem]
	private var cancelled = false
	private let reservationID = UUID()
	private var submitted: Set<Int> = []
	private(set) var collateral: [QueueItem] = []
	private(set) var busy = false
	private(set) var reply = Reply.none
	private(set) var results: [Int: Result] = [:]
	var problem: ConnectionForm.Model.Problem?

	init(queue: MovieQueue.Model, rows: [QueueItem]) {
		self.queue = queue
		self.rows = rows
	}

	func cancel() { cancelled = true }

	struct Preview {
		let targets: [QueueItem]
		let collateral: [QueueItem]
		let consequences: String
	}

	// Radarr matches parsed titles within a movie. Queue titles are release names,
	// so treat other pending rows for that movie as possible effects, never targets.
	private func relatedPending(to targets: [QueueItem], excluding selection: Set<Int>) -> [QueueItem] {
		let movies = Set(targets.filter(\.pendingRelease).compactMap(\.matchedID))
		guard !movies.isEmpty else { return [] }
		return (queue.items ?? rows).filter { row in
			guard !selection.contains(row.id), row.pendingRelease, row.downloadId?.isEmpty != false,
				let movie = row.matchedID else { return false }
			return movies.contains(movie)
		}
	}

	func preview(_ action: QueueAction, selection: Set<Int>) -> Preview {
		let targets = rows.filter { selection.contains($0.id) && $0.supports(action) }
		let related = relatedPending(to: targets, excluding: selection)
		var effects: [String]
		switch action {
		case .grab:
			effects = ["Ask Radarr to start downloading now, bypassing any delay. The client may still be unavailable."]
		case .remove(let removal):
			effects = removalEffects(removal, tracked: targets.contains { !$0.pendingRelease })
		}
		if targets.contains(where: { $0.pendingRelease }) {
			effects.append("Radarr may also clear unselected pending releases for the same movie, even those not shown.")
			if !related.isEmpty { effects.append("Potentially affected in this list: \(related.count).") }
		}
		return Preview(targets: targets, collateral: related, consequences: effects.joined(separator: " "))
	}

	private func removalEffects(_ removal: QueueAction.Removal, tracked: Bool) -> [String] {
		var effects = ["Remove from the Radarr queue."]
		switch removal.client {
		case .keep:
			effects.append("Leave client data alone.")
			if tracked && removal.block == .none { effects.append("Tracked downloads may be ignored.") }
		case .category: effects.append("Move downloads to the client’s post-import category.")
		case .delete: effects.append("Remove downloads from the client and delete their data. This can’t be undone.")
		}
		if tracked && removal.block != .none { effects.append("Radarr marks tracked downloads as failed.") }
		switch removal.block {
		case .none: effects.append("No blocklist or replacement search.")
		case .block: effects.append("Blocklist releases without requesting replacements.")
		case .replace: effects.append("Blocklist releases and allow replacement downloads.")
		}
		return effects
	}

	func confirm(_ action: QueueAction, selection: Set<Int>) async {
		guard !cancelled, !busy, results.isEmpty, queue.current, !queue.reviewing, !queue.loading else { return }
		let chosen = rows.filter { selection.contains($0.id) }
		guard !chosen.isEmpty else { return }
		for row in chosen { results[row.id] = row.supports(action) ? .notSent : .ineligible }
		guard results.values.contains(.notSent) else { return }
		let commands = queue.session.commands
		let removal = CommandJobs.QueueRemoval(id: reservationID, rows: chosen.filter { results[$0.id] == .notSent })
		guard !queue.session.historyChanges.conflicts(with: removal.sources(), reportsFailure: action.reportsFailure),
			commands.reserve(removal) else {
			for row in chosen where results[row.id] == .notSent { results[row.id] = .busy }
			return
		}
		defer {
			let affected: Set<Int> = reply == .accepted || reply == .uncertain ? submitted : []
			commands.finish(removal, submitted: affected, unresolved: affected.filter { results[$0] != .absent })
		}
		await withReview { await submit(action, removal: removal, selection: selection) }
	}

	private func submit(_ action: QueueAction, removal: CommandJobs.QueueRemoval, selection: Set<Int>) async {
		let chosen = removal.rows
		let activity = queue.session.activityRevision
		guard let snapshot = await refresh(), queue.current, !cancelled else { return }
		for row in chosen where results[row.id] == .notSent {
			guard let current = snapshot[row.id], row.sameEntry(as: current), current.supports(action) else {
				results[row.id] = .stale
				continue
			}
			submitted.insert(row.id)
			results[row.id] = .unknown
		}
		guard !submitted.isEmpty else { return }
		collateral = relatedPending(to: chosen.filter { submitted.contains($0.id) }, excluding: selection)
		// Keep invalidation scoped to the connection that dispatched the write.
		let history = queue.session.historyChanges
		let sources = removal.sources(for: submitted)
		let blocklist = queue.session.blocklistChanges
		do {
			try await queue.session.withMutation(
				activity: activity, isCurrent: {
					self.queue.actionIsCurrent && !self.cancelled
						&& !history.conflicts(with: sources, reportsFailure: action.reportsFailure)
				},
				{ [submitted] client in try await client.applyQueueAction(action, ids: submitted) }
			)
			reply = .accepted
		} catch is RadarrWriteError {
			reply = .uncertain
		} catch is CancellationError {
			// No dispatch: even a bulk operation has no effects to reconcile.
			for id in submitted { results[id] = .notSent }
			submitted.removeAll()
			collateral.removeAll()
			return
		} catch RadarrError.http(405) {
			reply = .unsupported
		} catch {
			// Bulk grab can return 404 after downloading earlier releases.
			reply = submitted.count > 1 ? .uncertain : .rejected
		}
		if reply == .accepted || reply == .uncertain {
			let before = queue.session.activityRevision
			queue.invalidateAfterWrite(history)
			if reply == .accepted, case .remove = action, queue.session.historyChanges === history {
				queue.session.commands.didRemove(reservationID, submitted: submitted, before: before)
			}
			if case .remove(let removal) = action, removal.block != .none { blocklist.revision = UUID() }
		}
		await reconcile()
	}

	func recheck() async {
		guard !cancelled, queue.current, !busy, !queue.reviewing, !queue.loading, !results.isEmpty else { return }
		await withReview { await reconcile() }
		queue.session.commands.retainUnresolved(reservationID, ids: submitted.filter { results[$0] != .absent })
	}

	private func withReview(_ operation: () async -> Void) async {
		busy = true
		queue.reviewing = true
		await operation()
		await queue.finishReview()
		busy = false
	}

	private func reconcile() async {
		let observed = rows.filter { submitted.contains($0.id) } + collateral
		for row in observed { results[row.id] = .unknown }
		guard let snapshot = await refresh() else { return }
		for row in observed {
			if let latest = snapshot[row.id] {
				results[row.id] = row.sameEntry(as: latest) ? .present : .changed
			} else {
				results[row.id] = .absent
			}
		}
	}

	private func refresh() async -> [Int: QueueItem]? {
		problem = nil
		do {
			return try await queue.actionSnapshot()
		} catch {
			if queue.current { problem = ConnectionForm.Model.Problem(error) }
			return nil
		}
	}
}
