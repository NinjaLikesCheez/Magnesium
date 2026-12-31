import Common
import Foundation
import Observation
import RadarrAPI

extension ServerOperations {
	enum Problem: VisualError, Identifiable {
		case unavailable, changed, rejected, log, missing, unsupported
		var id: Self { self }
		var title: String { "Server Operations" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .unavailable: "Couldn’t load current server data. Check the connection and refresh."
			case .changed: "Server state changed. Nothing was sent. Refresh and review again."
			case .rejected: "Radarr rejected this request. Check permissions and refresh."
			case .log: "Couldn’t read this log. Only UTF-8 logs up to 2 MiB are supported."
			case .missing: "This log is no longer available. Refresh the file list."
			case .unsupported: "This server doesn’t support this request or access is restricted."
			}
		}
	}

	enum Outcome: String {
		case queued = "Queued"
		case running = "Running"
		case completed = "Completed"
		case failed = "Command failed or stopped"
		case rejected = "Request rejected"
		case restarting = "Restart accepted. Waiting for a new server start time…"
		case installing = "Waiting for the new version. Radarr may go offline temporarily."
		case stopping = "Shutdown accepted. Radarr may go offline."
		case expectedOffline = "Unreachable after shutdown, as expected. Exit cannot be verified remotely."
		case restarted = "Reconnected to a new Radarr process"
		case installed = "Reconnected to the requested version"
		case uncertain = "No reliable reply. Checking status without sending the request again."
		case unverified = "Couldn’t confirm the outcome. Check the server before doing anything else."
	}

	struct Review: Identifiable {
		let id: UUID
		let action: ServerOperationAction
		let server: ServerLifecycle
		let task: AdminTask?
	}

	@Observable @MainActor final class Model {
		// A reservation outlives a pushed screen but never follows a replaced connection.
		private static let models = NSMapTable<RadarrSession, Model>(
			keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
		private weak var session: RadarrSession?
		private let generation: UUID
		private var revision = UUID()
		private var command: ServerOperationCommand?
		private var accepted = false
		private var configured = false
		private(set) var pending: Review?
		private(set) var outcome: Outcome?
		private(set) var lastAction: ServerOperationAction?
		private(set) var checking = false
		private(set) var busy = false
		private(set) var stale = true
		private(set) var server: ServerLifecycle?
		private(set) var tasks: [AdminTask]?
		private(set) var history: [ServerLifecycleUpdate]?
		private(set) var active: [ServerOperationCommand] = []
		var problem: Problem?

		static func shared(_ session: RadarrSession) -> Model {
			if let model = models.object(forKey: session), model.generation == session.generation { return model }
			let model = Model(session)
			models.setObject(model, forKey: session)
			return model
		}

		private init(_ session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		private var current: Bool { session?.generation == generation }
		private var localWork: Bool { session?.commands.jobs.values.contains(where: \.reservesMovies) != false }
		var canSubmit: Bool {
			current && session?.adminWrite == nil && !stale && !busy && pending == nil && active.isEmpty && !localWork
		}
		var available: String? { history?.first { $0.latest && $0.installable && !$0.installed }?.version }
		var canInstall: Bool {
			guard let available, let server else { return false }
			return canSubmit && configured && server.supports(available)
		}

		func review(_ action: ServerOperationAction) -> Review? {
			guard canSubmit, let server else { return nil }
			var task: AdminTask?
			switch action {
			case .maintenance(let id, let job):
				guard let row = tasks?.first(where: { $0.id == id }), row.maintenance == job else { return nil }
				task = row
			case .install(let version): guard canInstall, available == version else { return nil }
			case .restart: guard server.started != nil else { return nil }
			case .clearEvents, .shutdown: break
			}
			return Review(id: revision, action: action, server: server, task: task)
		}

		func load() async {
			guard current, !busy, !checking, let session else { return }
			busy = true
			defer { busy = false }
			problem = nil
			revision = UUID()
			do {
				let status = try await session.withClient { try await $0.lifecycle() }
				guard current else { return }
				let schedule = try? await session.withClient { try await $0.scheduledTasks() }
				guard current else { return }
				let updates = try? await session.withClient { try await $0.updateHistory() }
				guard current else { return }
				let enabled = status.builtIn ? try? await session.withClient { try await $0.builtInUpdater() } : false
				guard current else { return }
				let jobs = try await session.withClient { try await $0.activeOperations() }
				guard current else { return }
				server = status
				tasks = schedule
				history = updates
				configured = enabled == true
				active = jobs
				stale = false
			} catch {
				stale = true
				if current && !Task.isCancelled { problem = .unavailable }
			}
		}

		func submit(_ review: Review) async {
			guard current, let session, canSubmit, revision == review.id else { problem = .changed; return }
			session.adminWrite = review.id
			defer {
				if pending == nil && session.adminWrite == review.id { session.adminWrite = nil }
			}
			revision = UUID()
			busy = true
			defer { busy = false }
			problem = nil
			let activity = session.activityRevision
			do {
				try await session.withClient { client in
					guard try await client.lifecycle() == review.server else { throw RadarrError.validation }
					if let task = review.task, try await !client.scheduledTasks().contains(task) { throw RadarrError.validation }
					if case .install(let version) = review.action {
						guard review.server.supports(version), try await client.builtInUpdater(),
							try await client.updateHistory().contains(where: {
								$0.latest && $0.version == version && $0.installable && !$0.installed
							}) else { throw RadarrError.validation }
					}
					guard try await client.activeOperations().isEmpty else { throw RadarrError.validation }
				}
			} catch {
				stale = true
				if current { problem = .changed }
				return
			}
			guard current else { return }
			lastAction = review.action
			outcome = nil
			command = nil
			accepted = false
			stale = true
			do {
				let job = try await session.withMutation(
					activity: activity, isCurrent: { self.current && session.adminWrite == review.id && !self.localWork },
					{ try await $0.startOperation(review.action) })
				pending = review
				accepted = true
				if let job { apply(job) } else { outcome = review.action == .restart ? .restarting : .stopping }
			} catch RadarrWriteError.uncertain {
				pending = review
				outcome = .uncertain
			} catch {
				pending = nil
				outcome = .rejected
				problem = error is CancellationError ? .changed : .rejected
			}
		}

		private func apply(_ job: ServerOperationCommand) {
			command = job
			if job.active {
				outcome = job.status == .queued ? .queued : .running
			} else if job.succeeded, case .install = pending?.action {
				outcome = .installing
			} else {
				finish(job.succeeded ? .completed : .failed)
			}
		}

		private func finish(_ result: Outcome) {
			if let pending, session?.adminWrite == pending.id { session?.adminWrite = nil }
			pending = nil
			outcome = result
			stale = true
		}

		static let checkLimit = 8

		func observe(sleep: () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) async {
			guard let id = pending?.id else { return }
			for _ in 0..<Self.checkLimit {
				do { try await sleep() } catch { return }
				guard current, !Task.isCancelled, pending?.id == id else { return }
				await check()
				if pending?.id != id || outcome == .expectedOffline { return }
			}
			if pending?.id == id { outcome = .unverified }
		}

		func check() async {
			guard !checking, !busy, current, let session, let pending else { return }
			checking = true
			defer { checking = false }
			if let command, command.active {
				do {
					let job = try await session.withClient { try await $0.operationStatus(command) }
					guard current else { return }
					apply(job)
					if self.pending == nil { return }
				} catch { if !current || Task.isCancelled { return } }
			}
			switch pending.action {
			case .maintenance, .clearEvents:
				// Without a returned ID even a same-name command could belong to another user.
				if command == nil, let jobs = try? await session.withClient({ try await $0.activeOperations() }) {
					active = jobs
				}
			case .restart, .shutdown, .install:
				do {
					let status = try await session.withClient { try await $0.lifecycle() }
					guard current else { return }
					server = status
					if case .install(let target) = pending.action, status.version == target {
						finish(.installed)
					} else if let before = pending.server.started, let now = status.started, now > before,
						pending.action == .restart || pending.action == .shutdown {
						finish(.restarted)
					} else if outcome == .expectedOffline { outcome = .unverified }
				} catch RadarrError.transport where accepted && pending.action == .shutdown {
					outcome = .expectedOffline
				} catch { return }
			}
		}

		func dismissTracking() {
			guard !busy, !checking, outcome == .unverified || outcome == .expectedOffline else { return }
			if let pending, session?.adminWrite == pending.id { session?.adminWrite = nil }
			pending = nil
			stale = true
		}
	}
}
