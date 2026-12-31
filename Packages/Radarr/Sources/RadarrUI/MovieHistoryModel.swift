import Foundation
import Observation
import RadarrAPI

/// Shared between the tab and movie timelines, never across connection generations.
@MainActor @Observable final class HistoryChanges {
	enum Outcome { case sending, accepted, uncertain }
	var outcomes: [Int: Outcome] = [:]
	private(set) var unresolved: [Int: HistoryEvent] = [:]
	private var pending: [UUID: HistoryEvent] = [:]
	private var predecessors: [UUID: Set<Int>] = [:]
	private(set) var ambiguous = Set<UUID>()
	private(set) var superseded = Set<Int>()
	var revision = UUID()
	// History-only refreshes must not revoke queue writes. The weak queue is just the read-back target.
	private(set) var activityRevision = UUID()
	@ObservationIgnored weak var queue: MovieQueue.Model?

	func isPending(_ event: HistoryEvent) -> Bool {
		pending.values.contains { $0.sameDownload(as: event) }
			|| unresolvedConflict(with: [ImportSourceReservation(downloadID: event.downloadId, paths: [])])
	}

	// Match the download independently of movie attribution. No path is known from History.
	func conflicts(with sources: [ImportSourceReservation], reportsFailure: Bool = true) -> Bool {
		if reportsFailure && unresolvedConflict(with: sources) { return true }
		return pending.values.contains { event in
			let download = ImportSourceReservation(downloadID: event.downloadId, paths: [])
			return sources.contains(where: download.conflicts)
		}
	}

	private func unresolvedConflict(with sources: [ImportSourceReservation]) -> Bool {
		unresolved.values.contains { event in
			let download = ImportSourceReservation(downloadID: event.downloadId, paths: [])
			return sources.contains(where: download.conflicts)
		}
	}

	// Release only the cross-action exclusion. Never make this grab replayable.
	func acknowledge(_ event: HistoryEvent) {
		guard unresolved[event.id]?.matchesGrab(event) == true else { return }
		unresolved[event.id] = nil
	}

	func reserve(_ event: HistoryEvent) -> UUID {
		let attempt = UUID()
		pending[attempt] = event
		outcomes[event.id] = .sending
		return attempt
	}

	func authorizes(_ attempt: UUID, for event: HistoryEvent) -> Bool {
		pending[attempt]?.matchesGrab(event) == true && !superseded.contains(event.id) && !ambiguous.contains(attempt)
	}

	func finish(_ attempt: UUID) {
		guard let event = pending.removeValue(forKey: attempt) else { return }
		if outcomes[event.id] == .uncertain { unresolved[event.id] = event }
		predecessors[attempt] = nil
		ambiguous.remove(attempt)
		if outcomes[event.id] == .sending { outcomes[event.id] = nil }
	}

	func validated(_ records: [HistoryEvent], for attempt: UUID) {
		// Only the scoped, newest-first preflight can identify known predecessors.
		predecessors[attempt] = Set(records.dropFirst().map(\.id))
	}

	func observe(_ rows: [HistoryEvent], shifted: Bool = false) {
		for (attempt, grab) in pending {
			guard let latest = rows.first(where: { $0.id == grab.id || $0.sameDownload(as: grab) }),
				!latest.matchesGrab(grab) else { continue }
			if !shifted && rows.contains(where: { $0.id == grab.id }) {
				superseded.insert(grab.id)
			} else if predecessors[attempt]?.contains(latest.id) != true {
				// Request start time cannot tell us when the server processed this page.
				// Revoke this attempt only, not the grab for the rest of the session.
				ambiguous.insert(attempt)
			}
		}
	}

	func invalidateActivity(excluding writer: MovieQueue.Model? = nil) {
		revision = UUID()
		activityRevision = UUID()
		if queue !== writer { queue?.invalidateActivity() }
	}
}

extension MovieHistory {
	@MainActor @Observable final class Model {
		let session: RadarrSession
		let movieID: Int?
		private let generation: UUID
		private let pageSize: Int
		private var token: UUID?
		private var loadingRevision: UUID?
		private var total: Int?
		private var revision: UUID?
		private(set) var items: [HistoryEvent]?
		private(set) var nextPage: Int?
		private(set) var failedPage: Int?
		var problem: ConnectionForm.Model.Problem?
		var selected: Int? {
			didSet { snapshot = items?.first { $0.id == selected } }
		}
		private(set) var snapshot: HistoryEvent?
		var snapshotIsListed: Bool { items?.contains { $0.id == selected } == true }
		var loading: Bool { token != nil }
		var loadingCurrentRevision: Bool { loading && loadingRevision == session.historyChanges.revision }
		var stale: Bool { revision != session.historyChanges.revision || failedPage != nil }

		init(session: RadarrSession, movieID: Int? = nil, pageSize: Int = 50) {
			self.session = session
			self.movieID = movieID
			generation = session.generation
			self.pageSize = pageSize
		}

		func refreshVisible() async {
			await load(window: visiblePages(count: items?.count, pageSize: pageSize))
		}

		func load(page: Int = 1, window: Int = 1) async {
			guard !Task.isCancelled, generation == session.generation, page == 1 || page == nextPage else { return }
			let pageSize = self.pageSize * window
			let request = UUID()
			let version = session.historyChanges.revision
			token = request
			loadingRevision = version
			defer { if token == request { token = nil } }
			do {
				let result = try await session.withClient { [pageSize, movieID] client in
					try await client.history(page: page, pageSize: pageSize, movieID: movieID)
				}
				guard token == request, generation == session.generation, version == session.historyChanges.revision,
					!Task.isCancelled else { return }
				var rows: [HistoryEvent] = page == 1 ? [] : items ?? []
				var ids = Set(rows.map(\.id))
				// Offset pagination can skip events as well as duplicate them. Rebase once, not in a retry loop.
				if page > 1 && (revision != version || result.page != page || total != result.totalRecords
					|| result.records.contains(where: { ids.contains($0.id) })) {
					// Check conflicts before suspending. A shifted page cannot prove permanent supersession.
					session.historyChanges.observe(result.records, shifted: true)
					await load()
					return
				}
				rows.append(contentsOf: result.records.filter { ids.insert($0.id).inserted })
				session.historyChanges.observe(rows)
				items = rows
				if let selected, let current = rows.first(where: { $0.id == selected }) {
					snapshot = current
				}
				total = result.totalRecords
				nextPage = result.records.count == pageSize && rows.count < result.totalRecords ? page + window : nil
				revision = version
				failedPage = nil
				problem = nil
			} catch {
				guard token == request, generation == session.generation, version == session.historyChanges.revision,
					!Task.isCancelled else { return }
				failedPage = page
				problem = Self.problem(for: error)
			}
		}

		private static func problem(for error: any Error) -> ConnectionForm.Model.Problem {
			switch error as? RadarrError {
			case .http(404), .http(405): .unsupported
			default: ConnectionForm.Model.Problem(error)
			}
		}

		func related(to id: Int) -> [HistoryEvent] {
			guard let items, let event = items.first(where: { $0.id == id }) ?? snapshot, event.id == id else { return [] }
			return items.filter { $0.id != id && $0.sameDownload(as: event) }
		}

		func outcome(_ id: Int) -> HistoryChanges.Outcome? {
			generation == session.generation ? session.historyChanges.outcomes[id] : nil
		}

		var unresolvedFailures: [HistoryEvent] {
			guard generation == session.generation else { return [] }
			return session.historyChanges.unresolved.values.filter { movieID == nil || $0.movieId == movieID }
				.sorted { $0.id > $1.id }
		}

		func acknowledge(_ event: HistoryEvent) {
			guard generation == session.generation else { return }
			session.historyChanges.acknowledge(event)
		}

		func canMark(_ id: Int) -> Bool {
			guard outcome(id) == nil, let grab = eligibleGrab(id) else { return false }
			return !session.historyChanges.isPending(grab) && !session.commands.removalBusy(for: grab)
		}

		private func eligibleGrab(_ id: Int) -> HistoryEvent? {
			guard !loading, !stale, generation == session.generation, !session.historyChanges.superseded.contains(id),
				let items, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
			let event = items[index]
			// Only the latest attempt for this movie/download pair can still be actionable.
			guard event.eventType == "grabbed", event.matchedMovie != nil,
				let download = event.downloadId, !download.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				!items[..<index].contains(where: { $0.sameDownload(as: event) }) else { return nil }
			return event
		}

		func markFailed(_ event: HistoryEvent) async {
			guard !Task.isCancelled, outcome(event.id) == nil, !session.historyChanges.isPending(event),
				!session.commands.removalBusy(for: event), eligibleGrab(event.id)?.matchesGrab(event) == true else { return }
			let changes = session.historyChanges
			let validatedRevision = changes.revision
			let activity = session.activityRevision
			let attempt = changes.reserve(event)
			problem = nil
			// Reserve the event across both timelines while checking for changes made outside this session.
			defer { changes.finish(attempt) }
			do {
				let latest = try await session.withClient { [pageSize] client in
					try await client.history(page: 1, pageSize: pageSize, movieID: event.movieId, downloadID: event.downloadId)
				}
				guard !Task.isCancelled, eligibleGrab(event.id)?.matchesGrab(event) == true else { return }
				guard latest.records.first?.matchesGrab(event) == true else {
					changes.revision = UUID()
					await load()
					return
				}
				changes.validated(latest.records, for: attempt)
			} catch {
				guard generation == session.generation, !Task.isCancelled else { return }
				problem = Self.problem(for: error)
				return
			}
			do {
				// Credentials can suspend while a refresh supersedes the validated grab.
				try await session.withMutation(activity: activity, isCurrent: {
					changes.revision == validatedRevision && self.outcome(event.id) == .sending
						&& changes.authorizes(attempt, for: event)
						&& !self.session.commands.removalBusy(for: event)
						&& self.eligibleGrab(event.id)?.matchesGrab(event) == true
				}, { try await $0.markFailed(historyID: event.id) })
				changes.outcomes[event.id] = .accepted
			} catch is RadarrWriteError {
				// A later failure with the same download ID isn't proof this POST succeeded.
				changes.outcomes[event.id] = .uncertain
			} catch {
				guard generation == session.generation else { return }
				if error is CancellationError {
					if changes.ambiguous.contains(attempt) {
						// No dispatch. Refresh the timeline; another confirmation requires a new scoped preflight.
						revision = nil
						await load()
					}
					return
				}
				problem = Self.problem(for: error)
				return
			}
			guard generation == session.generation else { return }
			changes.invalidateActivity()
			session.blocklistChanges.revision = UUID()
			// An unopened queue has no cache and loads on its first appearance.
			let activeQueue = changes.queue
			async let queue: Void? = activeQueue?.load()
			await load()
			_ = await queue
		}
	}
}
