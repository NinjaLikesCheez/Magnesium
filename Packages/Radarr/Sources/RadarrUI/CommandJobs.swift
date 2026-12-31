import Foundation
import Observation
import RadarrAPI

struct CommandJob: Identifiable, Equatable {
	enum State: Equatable {
		case submitting, rejected(RadarrError), submissionUncertain
		case queued, running, cancelling, cancellationUncertain, unavailable, vanished
		case completed, failed, cancelled
	}

	let id = UUID()
	let request: CommandRequest
	let movies: [String]
	fileprivate(set) var command: RadarrCommand?
	fileprivate(set) var state: State = .submitting
	fileprivate(set) var cancellationAttempted = false
	fileprivate(set) var cancellationUnconfirmed = false
	var canCancel: Bool { state == .queued && !cancellationAttempted }
	// DELETE removes the in-memory entry, but Radarr can restore the queued row on restart.
	// Only a command resource with terminal status settles the reservation without dismissal.
	var removedFromQueueOnly: Bool { state == .cancelled && command?.status == .queued }
	var canCheckStatus: Bool { needsObservation || state == .vanished || removedFromQueueOnly }
	var reservesMovies: Bool {
		switch state {
		case .rejected, .completed, .failed: false
		case .cancelled: removedFromQueueOnly
		default: true
		}
	}
	var canDismiss: Bool {
		switch state {
		case .rejected, .submissionUncertain, .cancellationUncertain, .vanished, .completed, .failed, .cancelled: true
		case .submitting, .queued, .running, .cancelling, .unavailable: false
		}
	}
	var needsObservation: Bool {
		switch state {
		case .queued, .running, .unavailable, .cancellationUncertain: true
		default: false
		}
	}
}

/// One tracker per saved connection generation. Only explicit user actions submit or cancel.
@MainActor @Observable final class CommandJobs {
	private weak var session: RadarrSession?
	private(set) var jobs: [CommandRequest: CommandJob] = [:]
	private(set) var refreshID = UUID()
	private var wake = UUID()
	private var reads: [UUID: UUID] = [:]
	struct ImportOutcome {
		enum FileStatus: Equatable {
			case newMatchingSize, previousPresent, missingPrevious, readFailed, unresolved

			init(_ files: [MovieFile]?, previous: Int?, size: Int64?) {
				guard let files else { self = .readFailed; return }
				guard let previous else { self = .unresolved; return }
				if files.isEmpty {
					self = previous > 0 ? .missingPrevious : .unresolved
					return
				}
				guard files.count == 1, let file = files.first, let id = file.id, id > 0 else {
					self = .unresolved
					return
				}
				if id == previous {
					self = .previousPresent
				} else if let size, file.size == size {
					self = .newMatchingSize
				} else {
					self = .unresolved
				}
			}
		}
		var files: [Int: FileStatus] = [:]
		var queueCount: Int?
	}
	private(set) var outcomes: [UUID: ImportOutcome] = [:]
	private var checkingImports: Set<UUID> = []
	var searchJobs: [CommandJob] {
		jobs.values.filter {
			$0.request != .refreshCollections && $0.request != .resetQualityDefinitions
				&& $0.request.scan == nil && $0.request.maintenanceID == nil
		}
	}

	func maintenance(for id: Int) -> CommandJob? {
		jobs.values.first { $0.request.maintenanceID == id }
	}

	func blocksMovieEdit(for id: Int) -> Bool {
		importPending(for: id) || pendingMaintenance(for: id) != nil
	}

	func pendingMaintenance(for id: Int) -> CommandJob? {
		guard let job = maintenance(for: id), job.reservesMovies else { return nil }
		return job
	}

	func importPending(for id: Int, excluding owner: UUID? = nil) -> Bool {
		jobs.values.contains { job in
			guard job.id != owner, job.reservesMovies, case .manualImport(let review) = job.request else { return false }
			return review.files.contains { $0.movieId == id }
		}
	}

	var scans: [CommandJob] { jobs.values.filter { $0.request.scan != nil } }

	struct QueueRemoval: Identifiable {
		let id: UUID
		var rows: [QueueItem]
		var pendingMovies: Set<Int> { Set(rows.filter(\.pendingRelease).compactMap(\.matchedID)) }
		var uncertain = false
		func sources(for ids: Set<Int>? = nil) -> [ImportSourceReservation] {
			rows.compactMap { row in
				guard !row.pendingRelease else { return nil }
				if let ids, !ids.contains(row.id) { return nil }
				return ImportSourceReservation(downloadID: row.downloadId, paths: [row.outputPath])
			}
		}
	}
	private var removals: [UUID: QueueRemoval] = [:]
	private let reviews = NSHashTable<ManualReview>.weakObjects()
	var uncertainRemovals: [QueueRemoval] { removals.values.filter(\.uncertain) }

	func track(_ review: ManualReview) { reviews.add(review) }

	func sourceBusy(_ source: ImportSourceReservation, excluding owner: UUID? = nil) -> Bool {
		guard let session else { return true }
		if session.edits.overlapsFileDeletion(source) { return true }
		if session.edits.removal?.overlapsDeletion(source) == true { return true }
		return session.edits.overlapsMove(source) || importSourceBusy(source, excluding: owner)
	}

	private func reservation(for request: CommandRequest) -> ImportSourceReservation? {
		if case .renameFile(let review) = request {
			return ImportSourceReservation(downloadID: nil, paths: [review.current, review.proposed])
		}
		return ImportSourceReservation(request)
	}

	func importSourceBusy(_ source: ImportSourceReservation, excluding owner: UUID? = nil) -> Bool {
		if removals.values.contains(where: { $0.sources().contains(where: source.conflicts) }) { return true }
		return jobs.values.contains { job in
			guard job.id != owner, job.reservesMovies, let other = reservation(for: job.request) else { return false }
			return source.conflicts(with: other)
		}
	}

	func removalBusy(for event: HistoryEvent) -> Bool {
		let download = ImportSourceReservation(downloadID: event.downloadId, paths: [])
		return removals.values.contains { $0.sources().contains(where: download.conflicts) }
	}

	func reserve(_ removal: QueueRemoval) -> Bool {
		// A pending action can clear other releases for the movie, including hidden ones.
		let movies = removal.pendingMovies
		let ids = Set(removal.rows.map(\.id))
		guard !removals.values.contains(where: { existing in
			!movies.isDisjoint(with: existing.pendingMovies) || existing.rows.contains { ids.contains($0.id) }
		}), !removal.sources().contains(where: { sourceBusy($0) }) else { return false }
		if !removal.rows.isEmpty { removals[removal.id] = removal }
		return true
	}

	func didRemove(_ id: UUID, submitted: Set<Int>, before: RadarrSession.ActivityRevision) {
		guard let session, let removal = removals[id] else { return }
		let sources = removal.sources(for: submitted)
		guard !sources.isEmpty, sources.count == submitted.count else { return }
		for review in reviews.allObjects {
			review.didRemove(sources, before: before, after: session.activityRevision)
		}
	}

	func finish(_ removal: QueueRemoval, submitted: Set<Int>, unresolved: Set<Int>) {
		// A local DELETE can finish between two preflight reads without a socket event.
		let sources = removal.sources(for: submitted)
		if !sources.isEmpty {
			for review in reviews.allObjects { review.invalidateIfOverlapping(sources) }
		}
		retainUnresolved(removal.id, ids: unresolved)
	}

	// Rechecks may shrink a reservation, never restore dismissed or previously resolved rows.
	func retainUnresolved(_ id: UUID, ids: Set<Int>) {
		guard var removal = removals[id] else { return }
		removal.rows.removeAll { !ids.contains($0.id) }
		removal.uncertain = true
		removals[id] = removal.rows.isEmpty ? nil : removal
	}

	func acknowledge(_ removal: QueueRemoval) {
		guard removals[removal.id]?.uncertain == true else { return }
		removals[removal.id] = nil
	}

	func scanJob(for target: DownloadScan) -> CommandJob? {
		scans.first { job in
			guard let scan = job.request.scan else { return false }
			return scan.path.utf8.elementsEqual(target.path.utf8)
				|| (scan.downloadClientId != nil && scan.downloadClientId == target.downloadClientId)
		}
	}
	var needsObservation: Bool { jobs.values.contains(where: \.needsObservation) }
	var observationID: UUID? { needsObservation || jobs.values.contains(where: \.removedFromQueueOnly) ? wake : nil }

	init(session: RadarrSession) { self.session = session }

	func invalidate() {
		session = nil
		jobs.removeAll()
		removals.removeAll()
		reads.removeAll()
		outcomes.removeAll()
	}

	func submit(
		_ request: CommandRequest, movies: [String] = [], activity: RadarrSession.ActivityRevision? = nil,
		qualityReview: UUID? = nil
	) async {
		guard let session, session.isConfigured, !Task.isCancelled, jobs[request] == nil else { return }
		if request == .resetQualityDefinitions && !session.qualitySizes.authorizesReset(qualityReview) { return }
		if request == .refreshCollections && !session.collections.consumeRefreshAuthorization() { return }
		let refreshActivity = request == .refreshCollections ? session.collectionActivity : nil
		if case .downloadedMoviesScan(let scan) = request, scan.downloadClientId != nil { return }
		if let scan = request.scan, scanJob(for: scan) != nil { return }
		let source = reservation(for: request)
		if let source, sourceBusy(source) { return }
		if let id = request.maintenanceID, maintenance(for: id) != nil || importPending(for: id) { return }
		if case .manualImport(let review) = request,
			!review.files.allSatisfy({ session.edits.canManageFiles($0.movieId) }) { return }
		let job = CommandJob(request: request, movies: movies)
		jobs[request] = job
		do {
			let command = try await session.withMutation(activity: activity, isCurrent: {
				if let refreshActivity { return refreshActivity == session.collectionActivity }
				if request == .resetQualityDefinitions { return session.qualitySizes.authorizesReset(qualityReview) }
				if let source, self.sourceBusy(source, excluding: job.id) { return false }
				if case .manualImport(let review) = request {
					return review.files.allSatisfy { session.edits.canManageFiles($0.movieId, importing: job.id) }
				}
				guard let id = request.maintenanceID else { return true }
				return !session.edits.saving.contains(id) && !session.edits.locationUnverified(id)
					&& session.edits.removal?.selection.contains(id) != true
			}, { try await $0.submit(request) })
			accept(command, for: job)
		} catch {
			guard jobs[request]?.id == job.id else { return }
			if error is CancellationError {
				// The client only emits CancellationError before dispatch.
				jobs[request] = nil
				return
			} else if let problem = error as? RadarrError {
				jobs[request]?.state = .rejected(problem)
				return
			} else {
				jobs[request]?.state = .submissionUncertain
				if let id = request.maintenanceID {
					session.edits.invalidateDisk(id)
					refreshID = UUID()
				}
			}
		}
		if jobs[request]?.id == job.id, case .manualImport(let review) = request {
			for file in review.files { session.edits.invalidateDisk(file.movieId) }
		}
	}

	/// Explicit local acknowledgement only. A stale queued row may never resolve a lost DELETE.
	func dismiss(_ job: CommandJob) {
		guard jobs[job.request] == job, job.canDismiss else { return }
		reads[job.id] = nil
		jobs[job.request] = nil
		outcomes[job.id] = nil
	}

	/// A completed command can contain failed imports. Report observations, never infer success from queue absence.
	func checkImport(_ job: CommandJob) async {
		guard let session, jobs[job.request] == job, job.canDismiss,
			case .manualImport(let review) = job.request, checkingImports.insert(job.id).inserted else { return }
		defer { checkingImports.remove(job.id) }
		let activity = session.activityRevision
		var result = ImportOutcome()
		for file in review.files {
			guard !Task.isCancelled, jobs[job.request] == job else { return }
			let files = try? await session.withClient { try await $0.movieFiles(file.movieId) }
			result.files[file.movieId] = ImportOutcome.FileStatus(
				files, previous: review.previous[file.movieId], size: review.sizes[file.movieId])
		}
		let queue = try? await session.withClient { try await $0.queueSnapshot() }
		guard !Task.isCancelled, jobs[job.request] == job else { return }
		guard activity == session.activityRevision else {
			outcomes[job.id] = nil
			return
		}
		result.queueCount = queue?.filter { row in
			if let download = review.target.downloadClientId { return row.downloadId == download }
			return review.files.contains { $0.movieId == row.movieId }
		}.count
		outcomes[job.id] = result
	}

	func cancel(_ job: CommandJob) async {
		guard let session, !Task.isCancelled, jobs[job.request] == job, job.canCancel,
			let command = job.command else { return }
		reads[job.id] = nil
		jobs[job.request]?.state = .cancelling
		jobs[job.request]?.cancellationAttempted = true
		do {
			try await session.withMutation { try await $0.cancel(command) }
			// DELETE succeeds only after removal from the in-memory queue. A later
			// GET can still see the old queued database row on this release.
			jobs[job.request]?.state = .cancelled
		} catch {
			guard jobs[job.request]?.id == job.id else { return }
			if error is CancellationError {
				jobs[job.request] = job
				wake = UUID()
				return
			}
			// A conflict can race a start or removal. A stale queued row cannot resolve it.
			let uncertain = error is RadarrWriteError || (error as? RadarrError) == .http(409)
			jobs[job.request]?.cancellationUnconfirmed = uncertain
			jobs[job.request]?.state = uncertain ? .cancellationUncertain : .unavailable
			if let current = jobs[job.request] { await reconcile(current) }
			wake = UUID()
		}
	}

	func eventsChanged() {
		// Restart only a sleeping observer; a storm must not starve in-flight GETs.
		if needsObservation, reads.isEmpty { wake = UUID() }
	}

	/// The active root owns this task. Cancelling it stops only GETs, never the server job.
	func observe(sleep: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) async {
		// Probe removed IDs on entry, never on the repeating timer for other jobs.
		var resuming = true
		while !Task.isCancelled {
			for job in jobs.values where job.needsObservation || (resuming && job.removedFromQueueOnly) {
				await reconcile(job)
			}
			resuming = false
			guard !Task.isCancelled, needsObservation else { return }
			do { try await sleep() } catch { return }
		}
	}

	func reconcile(_ job: CommandJob) async {
		guard let session, !Task.isCancelled, jobs[job.request] == job,
			job.canCheckStatus,
			let id = job.command?.id else { return }
		let token = UUID()
		reads[job.id] = token
		defer { if reads[job.id] == token { reads[job.id] = nil } }
		do {
			let command = try await session.withClient { try await $0.command(id, matching: job.request) }
			guard !Task.isCancelled, reads[job.id] == token else { return }
			accept(command, for: job)
		} catch {
			guard !Task.isCancelled, reads[job.id] == token, jobs[job.request] == job else { return }
			guard !job.removedFromQueueOnly else { return }
			if error as? RadarrError == .http(404) {
				jobs[job.request]?.state = .vanished
				if let movie = job.request.maintenanceID {
					session.edits.invalidateDisk(movie)
					refreshID = UUID()
				}
			} else {
				jobs[job.request]?.state = job.cancellationUnconfirmed ? .cancellationUncertain : .unavailable
				if !job.needsObservation { wake = UUID() }
			}
		}
	}

	private func accept(_ command: RadarrCommand, for job: CommandJob) {
		guard jobs[job.request] == job else { return }
		var updated = job
		updated.command = command
		switch command.status {
		case .queued:
			guard !job.removedFromQueueOnly else { return }
			updated.state = job.cancellationUnconfirmed ? .cancellationUncertain : .queued
		case .started:
			updated.cancellationUnconfirmed = false
			updated.state = .running
		case .completed:
			updated.state = .completed
			refreshID = UUID()
		case .failed, .aborted, .orphaned:
			updated.state = .failed
			if job.request.maintenanceID != nil { refreshID = UUID() }
		case .cancelled: updated.state = .cancelled
		}
		jobs[job.request] = updated
		// Expire evidence from before dispatch and from while the job was pending, not on every poll.
		if let id = job.request.maintenanceID, job.state == .submitting || !updated.reservesMovies {
			session?.edits.invalidateDisk(id)
		}
		// SwiftUI can coalesce a stop and restart in one frame. Wake even when
		// the observed Boolean would have remained true throughout that frame.
		if !job.needsObservation && updated.needsObservation { wake = UUID() }
	}
}
