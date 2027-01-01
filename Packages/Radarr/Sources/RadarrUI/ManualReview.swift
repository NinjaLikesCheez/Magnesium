import Foundation
import Observation
import RadarrAPI

@MainActor @Observable final class ManualReview: Identifiable {
	let preview: ImportInspection.Model
	private let snapshot: ImportInspection.Model.Confirmation
	private var revision = UUID()
	private var confirmingActivity: RadarrSession.ActivityRevision?
	private(set) var busy = false
	private(set) var options: ImportOptions?
	private(set) var results: [ImportCandidate] = []
	private struct Target: Equatable, Sendable {
		let id: Int
		let path: Data?
	}
	private var previous: [Int: Target] = [:]
	private var reviewedDisk: [UUID?] = []
	private var currentDisk: [UUID?] { selected.map { preview.session.edits.diskRevisions[$0.movieId] } }
	private var targetsAvailable: Bool { selected.allSatisfy { preview.session.edits.canManageFiles($0.movieId) } }
	var problem: ConnectionForm.Model.Problem?
	var mode = ReviewedImport.Mode.copy
	var edits: [ImportEdit] { didSet { invalidate() } }
	// A refreshed draft never renews the original folder scan or another sheet's consent.
	private var refreshedActivity: RadarrSession.ActivityRevision?
	var current: Bool { preview.confirmation(during: confirmingActivity ?? refreshedActivity) == snapshot }
	var canRefresh: Bool {
		!busy && !current && preview.confirmation(during: preview.session.activityRevision) == snapshot
	}
	var selected: [ImportEdit] { edits.filter(\.included) }
	var duplicateMovie: Bool {
		let ids = selected.map(\.movieId).filter { $0 > 0 }
		return Set(ids).count != ids.count
	}
	private var replacementPaths: [String] {
		selected.compactMap { edit in
			previous[edit.movieId]?.path.flatMap { String(bytes: $0, encoding: .utf8) }
		}
	}
	private var reservation: ImportSourceReservation {
		let target = snapshot.target
		return ImportSourceReservation(
			downloadID: target.downloadClientId,
			paths: [target.path] + selected.map { $0.item.path } + replacementPaths)
	}
	private var distinctSources: Bool {
		var seen: [ImportSourceReservation] = []
		for edit in selected {
			let source = ImportSourceReservation(downloadID: nil, paths: [edit.item.path])
			guard !seen.contains(where: source.conflicts) else { return false }
			seen.append(source)
		}
		return true
	}
	var canCheck: Bool {
		guard let options, current, !busy, !selected.isEmpty, !duplicateMovie, targetsAvailable else { return false }
		guard distinctSources, !preview.commands.sourceBusy(reservation) else { return false }
		return selected.allSatisfy { $0.valid(for: options) && $0.item.downloadId == snapshot.target.downloadClientId }
	}
	var approval: ReviewedImport? {
		guard canCheck, reviewedDisk == currentDisk else { return nil }
		return ReviewedImport(
			revision: revision, target: snapshot.target, mode: mode, edits: selected,
			rows: results, previous: previous.mapValues(\.id), replacementPaths: replacementPaths)
	}

	init?(_ preview: ImportInspection.Model) {
		guard let snapshot = preview.reviewSnapshot, let items = preview.items, !items.isEmpty else { return nil }
		self.preview = preview
		self.snapshot = snapshot
		edits = items.map(ImportEdit.init)
		preview.commands.track(self)
	}

	// Advance only an in-flight confirmation across this exact local write, never across an event.
	func didRemove(
		_ sources: [ImportSourceReservation], before: RadarrSession.ActivityRevision, after: RadarrSession.ActivityRevision
	) {
		guard confirmingActivity == before, !sources.contains(where: reservation.conflicts) else { return }
		confirmingActivity = after
	}

	func invalidateIfOverlapping(_ sources: [ImportSourceReservation]) {
		if sources.contains(where: reservation.conflicts) { invalidate() }
	}

	private func invalidate() {
		revision = UUID()
		results = []
		previous = [:]
		reviewedDisk = []
	}

	// A fallback poll can mask a missed event. Keep choices, not authorization.
	func refreshDraft() async {
		guard canRefresh, !Task.isCancelled else { return }
		invalidate()
		let token = revision
		let activity = preview.session.activityRevision
		let source = preview.source
		let filter = preview.filterExistingFiles
		busy = true
		problem = nil
		defer { busy = false }
		do {
			let choices = try await preview.session.withClient { [edits, target = snapshot.target] client in
				let rows = try await client.importCandidates(from: source, filterExistingFiles: filter)
				let fresh = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
				guard rows.count == edits.count else { throw RadarrError.invalidResponse }
				for edit in edits {
					guard let row = fresh[edit.id], row == edit.item,
						row.folderName.map({ Data($0.utf8) }) == edit.item.folderName.map({ Data($0.utf8) }),
						row.downloadId.map({ Data($0.utf8) }) == edit.item.downloadId.map({ Data($0.utf8) })
					else { throw RadarrError.invalidResponse }
				}
				if case .download(let item) = source {
					let queue = try await client.queueSnapshot()
					guard let row = queue.first(where: { $0.sameEntry(as: item) }),
						DownloadScan(.download(row)) == target else { throw RadarrError.invalidResponse }
				}
				return try await client.importOptions()
			}
			guard !Task.isCancelled, revision == token, preview.confirmation(during: activity) == snapshot else { return }
			options = choices
			refreshedActivity = activity
		} catch {
			guard preview.current, revision == token, !Task.isCancelled else { return }
			problem = ConnectionForm.Model.Problem(error)
		}
	}

	func load() async {
		guard current, !busy, options == nil else { return }
		busy = true
		problem = nil
		defer { busy = false }
		do {
			let choices = try await preview.session.withClient { try await $0.importOptions() }
			guard current, !Task.isCancelled else { return }
			options = choices
		} catch { report(error) }
	}

	func reprocess() async {
		guard canCheck, let options, !Task.isCancelled else { return }
		invalidate()
		let token = revision
		let disk = currentDisk
		busy = true
		problem = nil
		defer { busy = false }
		do {
			let rows = try await preview.session.withMutation(
				isCurrent: { self.current && self.revision == token },
				{ [selected] in try await $0.reprocess(selected, options: options) }
			)
			guard current, revision == token, !Task.isCancelled else { return }
			results = rows
			guard rows.allSatisfy({ $0.rejections?.isEmpty == true && ($0.movieFileId ?? 0) == 0 }) else { return }
			let files = try await targets()
			guard current, revision == token, !Task.isCancelled else { return }
			guard targetsAvailable, disk == currentDisk else { throw RadarrError.invalidResponse }
			reviewedDisk = disk
			previous = files
		} catch { if revision == token { report(error) } }
	}

	/// Zero means a verified empty library slot, never a failed read.
	private func targets(matching expected: [Int: Target]? = nil) async throws -> [Int: Target] {
		try await preview.session.withClient { [selected] client in
			// Radarr removes the previous file before copying or moving any replacement.
			var occupied = [ImportSourceReservation(downloadID: nil, paths: selected.map { $0.item.path })]
			var targets: [Int: Target] = [:]
			for edit in selected {
				let files = try await client.movieFiles(edit.movieId)
				let target: Target
				if let file = files.first {
					guard files.count == 1, let id = file.id, id > 0, let path = file.path else {
						throw RadarrError.invalidResponse
					}
					let replacement = ImportSourceReservation(downloadID: nil, paths: [path])
					guard !occupied.contains(where: replacement.conflicts) else { throw RadarrError.invalidResponse }
					occupied.append(replacement)
					// Conflict keys can veto a write, but only identical server bytes authorize it.
					target = Target(id: id, path: Data(path.utf8))
				} else {
					target = Target(id: 0, path: nil)
				}
				if let expected, expected[edit.movieId] != target { throw RadarrError.invalidResponse }
				targets[edit.movieId] = target
			}
			return targets
		}
	}

	func confirm(_ review: ReviewedImport) async {
		guard approval == review, let options, !Task.isCancelled else { return }
		busy = true
		defer { busy = false }
		let token = revision
		confirmingActivity = refreshedActivity ?? snapshot.activity
		defer { confirmingActivity = nil }
		do {
			let source = preview.source
			let filter = preview.filterExistingFiles
			try await preview.session.withClient { [selected] client in
				let fresh = try await client.importCandidates(from: source, filterExistingFiles: filter)
				for edit in selected {
					guard let row = fresh.first(where: { $0.id == edit.id }), row.size == review.sizes[edit.movieId],
						row.folderName.map({ Data($0.utf8) }) == edit.item.folderName.map({ Data($0.utf8) }),
						(row.movieFileId ?? 0) == 0,
						row.downloadId.map({ Data($0.utf8) }) == review.target.downloadClientId.map({ Data($0.utf8) })
					else { throw RadarrError.invalidResponse }
				}
				if case .download(let item) = source {
					let queue = try await client.queueSnapshot()
					guard let row = queue.first(where: { $0.sameEntry(as: item) }),
						DownloadScan(.download(row)) == review.target else { throw RadarrError.invalidResponse }
				}
			}
			guard current, token == revision else { return }
			_ = try await targets(matching: previous)
			guard current, token == revision, mode == review.mode, !Task.isCancelled else { return }
			// The scan contains automatic matches, not Radarr's decision for the edited selection.
			let rows = try await preview.session.withMutation(
				isCurrent: { self.current && self.revision == token },
				{ [selected] in try await $0.reprocess(selected, options: options) }
			)
			guard token == revision, mode == review.mode, !Task.isCancelled else { return }
			guard let activity = confirmingActivity, activity == preview.session.activityRevision else {
				invalidate()
				if preview.current { problem = ConnectionForm.Model.Problem(RadarrError.invalidResponse) }
				return
			}
			guard current else { return }
			guard rows == results,
				targetsAvailable, reviewedDisk == currentDisk else { throw RadarrError.invalidResponse }
			invalidate()
			await preview.submit(review, matching: snapshot, activity: activity)
		} catch {
			invalidate()
			report(error)
		}
	}

	private func report(_ error: any Error) {
		guard current, !Task.isCancelled else { return }
		switch error as? RadarrError {
		case .http(404), .http(405): problem = .unsupported
		default: problem = ConnectionForm.Model.Problem(error)
		}
	}
}
