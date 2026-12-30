import Foundation
import Observation
import RadarrAPI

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
			&& indexer == row.indexer && status == row.status && trackedDownloadState == row.trackedDownloadState
	}
}

/// One immutable selection source and at most one write per presentation.
@Observable @MainActor final class QueueReview: Identifiable {
	enum Result: String {
		case ineligible = "Skipped — unavailable for this action"
		case stale = "Skipped — changed or missing"
		case notSent = "Not sent"
		case unknown = "Queue status unknown"
		case absent = "No longer in the queue"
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
	private var submitted: Set<Int> = []
	private(set) var busy = false
	private(set) var reply = Reply.none
	private(set) var results: [Int: Result] = [:]
	var problem: ConnectionForm.Model.Problem?

	init(queue: MovieQueue.Model, rows: [QueueItem]) {
		self.queue = queue
		self.rows = rows
	}

	func cancel() { cancelled = true }

	func confirm(_ action: QueueAction, selection: Set<Int>) async {
		guard !cancelled, !busy, results.isEmpty, queue.current, !queue.reviewing, !queue.loading else { return }
		let chosen = rows.filter { selection.contains($0.id) }
		guard !chosen.isEmpty else { return }
		for row in chosen { results[row.id] = row.supports(action) ? .notSent : .ineligible }
		guard results.values.contains(.notSent) else { return }
		busy = true
		queue.reviewing = true
		defer {
			busy = false
			queue.reviewing = false
		}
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
		do {
			try await queue.session.withMutation { [submitted] client in
				try await client.applyQueueAction(action, ids: submitted)
			}
			reply = .accepted
		} catch RadarrError.http(405) {
			reply = .unsupported
		} catch {
			// Bulk grab can return 404 after downloading earlier releases.
			reply = submitted.count > 1 || error is RadarrWriteError ? .uncertain : .rejected
		}
		await reconcile()
	}

	func recheck() async {
		guard !cancelled, queue.current, !busy, !queue.reviewing, !queue.loading, !results.isEmpty else { return }
		busy = true
		queue.reviewing = true
		defer {
			busy = false
			queue.reviewing = false
		}
		await reconcile()
	}

	private func reconcile() async {
		for key in submitted { results[key] = .unknown }
		guard let snapshot = await refresh() else { return }
		for row in rows where submitted.contains(row.id) {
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
