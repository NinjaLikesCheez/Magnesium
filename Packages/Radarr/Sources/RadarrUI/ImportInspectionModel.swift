import Foundation
import Observation
import RadarrAPI

extension ImportInspection {
	@MainActor @Observable final class Model {
		let session: RadarrSession
		let source: ImportSource
		let commands: CommandJobs
		private var revision = UUID()
		private(set) var checking = false
		struct Confirmation: Equatable {
			let revision: UUID
			let target: DownloadScan
		}

		var job: CommandJob? { DownloadScan(source).flatMap { commands.scanJob(for: $0) } }
		var scan: Confirmation? {
			guard current, !loading, !checking, !stale, items != nil, job == nil,
				let target = DownloadScan(source) else { return nil }
			return Confirmation(revision: revision, target: target)
		}

		func submit(
			_ review: ReviewedImport, matching snapshot: Confirmation, activity: RadarrSession.ActivityRevision
		) async {
			guard !Task.isCancelled, scan == snapshot, review.target == snapshot.target else { return }
			revision = UUID()
			stale = true
			await commands.submit(.manualImport(review), activity: activity)
		}

		func confirm(_ approval: Confirmation) async {
			guard !Task.isCancelled, scan == approval else { return }
			checking = true
			defer { checking = false }
			let activity = session.activityRevision
			if case .download(let item) = source {
				do {
					let rows = try await session.withClient { try await $0.queueSnapshot() }
					guard activity == session.activityRevision,
						let row = rows.first(where: { $0.id == item.id }), row.sameEntry(as: item),
						DownloadScan(.download(row)) == approval.target else { throw RadarrError.invalidResponse }
				} catch {
					guard current, !Task.isCancelled else { return }
					problem = ConnectionForm.Model.Problem(error)
					stale = true
					return
				}
			}
			guard current, !Task.isCancelled, revision == approval.revision, items != nil else { return }
			revision = UUID()
			stale = true
			await commands.submit(.downloadedMoviesScan(approval.target), activity: activity)
		}

		private var request: UUID?
		private(set) var items: [ImportCandidate]?
		private(set) var stale = false
		var problem: ConnectionForm.Model.Problem?
		var loading: Bool { request != nil }
		var current: Bool { session.commands === commands && session.isConfigured }
		var filterExistingFiles = true {
			didSet {
				guard filterExistingFiles != oldValue else { return }
				request = nil
				items = nil
				stale = false
				problem = nil
			}
		}

		init(session: RadarrSession, source: ImportSource) {
			self.session = session
			self.source = source
			commands = session.commands
		}

		func load() async {
			guard current, !checking, !Task.isCancelled else { return }
			let token = UUID()
			revision = token
			request = token
			problem = nil
			defer { if request == token { request = nil } }
			do {
				let rows = try await session.withClient { [source, filterExistingFiles] client in
					try await client.importCandidates(from: source, filterExistingFiles: filterExistingFiles)
				}
				guard current, request == token, !Task.isCancelled else { return }
				items = rows
				stale = false
			} catch {
				guard current, request == token, !Task.isCancelled else { return }
				stale = true
				switch error as? RadarrError {
				case .http(404), .http(405): problem = .unsupported
				default: problem = ConnectionForm.Model.Problem(error)
				}
			}
		}
	}
}
