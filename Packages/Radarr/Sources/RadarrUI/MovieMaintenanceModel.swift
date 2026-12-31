import Foundation
import Observation
import RadarrAPI

extension MovieMaintenance {
	@Observable @MainActor final class Model {
		let id: Int
		private let session: RadarrSession
		private let generation: UUID
		private let commands: CommandJobs
		private struct Revision: Equatable {
			let activity: RadarrSession.ActivityRevision
			let disk: UUID?
		}
		private var revision: Revision?
		private(set) var preview: MovieRename?
		private(set) var problem: ConnectionForm.Model.Problem?
		private(set) var loading = false
		private var evidence: (jobID: UUID, revision: Revision, location: MovieRename.Location)?
		var location: MovieRename.Location? {
			guard let evidence, evidence.jobID == job?.id, evidence.revision == currentRevision else { return nil }
			return evidence.location
		}
		private var checking = false

		init(session: RadarrSession, id: Int) {
			self.id = id
			self.session = session
			generation = session.generation
			commands = session.commands
		}

		var job: CommandJob? { commands.maintenance(for: id) }
		private var currentRevision: Revision? {
			let edits = session.edits
			guard generation == session.generation, !edits.saving.contains(id), !edits.locationUnverified(id),
				!commands.importPending(for: id), edits.removal?.selection.contains(id) != true else { return nil }
			return Revision(activity: session.activityRevision, disk: edits.diskRevisions[id])
		}
		var available: Bool { job == nil && currentRevision != nil }
		var fresh: Bool { available && revision == currentRevision }

		func load() async {
			guard let snapshot = currentRevision, job == nil, !loading, !Task.isCancelled else { return }
			loading = true
			defer { loading = false }
			preview = nil
			problem = nil
			revision = snapshot
			do {
				let result = try await session.withClient { [id] in try await $0.renamePreview(id) }
				guard snapshot == currentRevision, job == nil, !Task.isCancelled else { return }
				preview = result
			} catch {
				guard snapshot == currentRevision, job == nil, !Task.isCancelled else { return }
				problem = ConnectionForm.Model.Problem(error)
			}
		}

		func submit(_ request: CommandRequest) async {
			guard available, request.maintenanceID == id, !Task.isCancelled else { return }
			if case .renameFile(let review) = request {
				guard fresh, preview?.review == review else { return }
			}
			preview = nil
			evidence = nil
			await commands.submit(request, activity: session.activityRevision)
		}

		func check() async {
			guard let job, job.canDismiss, case .renameFile(let review) = job.request,
				!checking, let snapshot = currentRevision else { return }
			checking = true
			defer { checking = false }
			let result = try? await session.withClient { try await $0.renameLocation(review) }
			guard self.job == job, !Task.isCancelled, snapshot == currentRevision else { return }
			evidence = (job.id, snapshot, result ?? .unknown)
		}

		func dismiss(_ job: CommandJob) {
			evidence = nil
			commands.dismiss(job)
		}
	}
}
