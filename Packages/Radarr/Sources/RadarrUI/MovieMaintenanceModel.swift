import Foundation
import Observation
import RadarrAPI

extension MovieMaintenance {
	@Observable @MainActor final class Model {
		let id: Int
		private let session: RadarrSession
		private let generation: UUID
		private let commands: CommandJobs
		private var revision: RadarrSession.ActivityRevision?
		private(set) var preview: MovieRename?
		private(set) var problem: ConnectionForm.Model.Problem?
		private(set) var loading = false
		private var evidence: (jobID: UUID, activity: RadarrSession.ActivityRevision, location: MovieRename.Location)?
		var location: MovieRename.Location? {
			guard let evidence, evidence.jobID == job?.id, evidence.activity == session.activityRevision else { return nil }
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
		var available: Bool {
			generation == session.generation && job == nil && !session.edits.saving.contains(id)
				&& !session.edits.locationUnverified(id) && session.edits.removal?.selection.contains(id) != true
		}
		var fresh: Bool { available && revision == session.activityRevision }

		func load() async {
			guard generation == session.generation, job == nil, !loading, !Task.isCancelled else { return }
			loading = true
			defer { loading = false }
			preview = nil
			problem = nil
			revision = session.activityRevision
			do {
				let result = try await session.withClient { [id] in try await $0.renamePreview(id) }
				guard generation == session.generation, job == nil, !Task.isCancelled else { return }
				preview = result
			} catch {
				guard generation == session.generation, job == nil, !Task.isCancelled else { return }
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
				!checking, generation == session.generation else { return }
			checking = true
			defer { checking = false }
			let activity = session.activityRevision
			let result = try? await session.withClient { try await $0.renameLocation(review) }
			guard self.job == job, !Task.isCancelled, generation == session.generation,
				activity == session.activityRevision else { return }
			evidence = (job.id, activity, result ?? .unknown)
		}

		func dismiss(_ job: CommandJob) {
			evidence = nil
			commands.dismiss(job)
		}
	}
}
