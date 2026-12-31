import Foundation
import Observation
import RadarrAPI

extension ImportInspection {
	@MainActor @Observable final class Model {
		let session: RadarrSession
		let source: ImportSource
		let commands: CommandJobs
		private var revision = UUID()
		struct Confirmation: Equatable {
			let revision: UUID
			let target: DownloadScan
			let activity: RadarrSession.ActivityRevision
		}

		var job: CommandJob? { DownloadScan(source).flatMap { commands.scanJob(for: $0) } }
		var scan: Confirmation? {
			// Manual inspection uses ImportItem, which can be narrower than the queue's outputPath.
			guard case .folder = source else { return nil }
			return reviewSnapshot
		}
		var reviewSnapshot: Confirmation? { confirmation(during: nil) }

		func confirmation(during activity: RadarrSession.ActivityRevision?) -> Confirmation? {
			guard current, !loading, !invalidated, let inspectedActivity, items != nil, job == nil,
				(activity ?? inspectedActivity) == session.activityRevision,
				let target = DownloadScan(source),
				!commands.sourceBusy(.init(downloadID: target.downloadClientId, paths: [target.path])) else { return nil }
			return Confirmation(revision: revision, target: target, activity: inspectedActivity)
		}

		func submit(
			_ review: ReviewedImport, matching snapshot: Confirmation, activity: RadarrSession.ActivityRevision
		) async {
			guard !Task.isCancelled, confirmation(during: activity) == snapshot,
				review.target == snapshot.target else { return }
			revision = UUID()
			invalidated = true
			await commands.submit(.manualImport(review), activity: activity)
		}

		func confirm(_ approval: Confirmation) async {
			guard !Task.isCancelled, scan == approval else { return }
			revision = UUID()
			invalidated = true
			await commands.submit(.downloadedMoviesScan(approval.target), activity: approval.activity)
		}

		private var request: UUID?
		private(set) var items: [ImportCandidate]?
		private var invalidated = false
		private var inspectedActivity: RadarrSession.ActivityRevision?
		var stale: Bool { invalidated || (items != nil && inspectedActivity != session.activityRevision) }
		var problem: ConnectionForm.Model.Problem?
		var loading: Bool { request != nil }
		var current: Bool { session.commands === commands && session.isConfigured }
		var filterExistingFiles = true {
			didSet {
				guard filterExistingFiles != oldValue else { return }
				request = nil
				items = nil
				inspectedActivity = nil
				invalidated = false
				problem = nil
			}
		}

		init(session: RadarrSession, source: ImportSource) {
			self.session = session
			self.source = source
			commands = session.commands
		}

		func load() async {
			guard current, !Task.isCancelled else { return }
			let token = UUID()
			let activity = session.activityRevision
			inspectedActivity = nil
			revision = token
			request = token
			problem = nil
			defer { if request == token { request = nil } }
			do {
				let rows = try await session.withClient { [source, filterExistingFiles] client in
					try await client.importCandidates(from: source, filterExistingFiles: filterExistingFiles)
				}
				guard current, request == token, !Task.isCancelled else { return }
				guard activity == session.activityRevision else {
					invalidated = true
					return
				}
				inspectedActivity = activity
				items = rows
				invalidated = false
			} catch {
				guard current, request == token, !Task.isCancelled else { return }
				invalidated = true
				switch error as? RadarrError {
				case .http(404), .http(405): problem = .unsupported
				default: problem = ConnectionForm.Model.Problem(error)
				}
			}
		}
	}
}
