import Common
import Foundation
import Observation
import TautulliAPI

extension AdministrationView {
	@MainActor @Observable final class Model {
		struct Review: Identifiable {
			let id = UUID()
			let action: AdministrationAction
		}

		enum Result: String, VisualError, Identifiable {
			case verified = "The updated history setting was confirmed."
			case refreshed = "Tautulli accepted the refresh and the list was reloaded."
			case accepted = "Backup request accepted. Verify completion on the server."
			case stale = "The entry changed or could not be verified. No change was sent."
			case rejected = "Request rejected. Check permissions and, for backups, available server disk space."
			case conflict = "The updated list does not match your change. Review the current setting."
			case unknown = "Outcome unknown. Check the server before making another request."
			case unavailable = "Could not check server capabilities. No controls are available."

			var id: Self { self }
			var title: String { "Tautulli Administration" }
			var subtitle: String { rawValue }
			var systemName: String { "exclamationmark.triangle" }
		}

		private let client: TautulliClient
		private let current: @MainActor () -> Bool
		private var generation = UUID()
		private var commands: Set<String> = []
		private let operations: ServerOperations
		var reserved: Set<AdministrationAction> { Set(operations.backups.keys) }

		func acknowledgement(for action: AdministrationAction) -> UUID? {
			guard enabled, current(), !busy, review == nil, let backup = operations.backups[action], !backup.pending
			else { return nil }
			return backup.id
		}

		func acknowledge(_ action: AdministrationAction, attempt: UUID) {
			guard acknowledgement(for: action) == attempt else { return }
			operations.backups[action] = nil
			result = nil
			problem = nil
		}
		private(set) var enabled = false
		private(set) var busy = false
		private(set) var rows: [MonitoringDirectory: [MonitoringRow]] = [:]
		private(set) var unavailable: Set<MonitoringDirectory> = []
		private(set) var result: Result?
		var review: Review?
		var problem: Result?

		init(client: TautulliClient, operations: ServerOperations, current: @escaping @MainActor () -> Bool) {
			self.operations = operations
			self.client = client
			self.current = current
		}

		func setEnabled(_ value: Bool) {
			guard value != enabled, !value || (!busy && current()) else { return }
			generation = UUID()
			enabled = value
			review = nil
			result = nil
			problem = nil
			commands.removeAll()
			rows.removeAll()
			unavailable.removeAll()
		}

		private func valid(_ token: UUID) -> Bool {
			enabled && token == generation && !Task.isCancelled && current()
		}

		func load() async {
			let token = generation
			guard valid(token), !busy, review == nil else { return }
			busy = true
			defer { busy = false }
			commands.removeAll()
			rows.removeAll()
			unavailable.removeAll()
			do {
				let available = try await client.administrationSupport { self.valid(token) }
				guard valid(token) else { return }
				commands = available
				for directory in MonitoringDirectory.allCases where valid(token) {
					await reload(directory, token: token)
				}
			} catch {
				if valid(token) { problem = .unavailable }
			}
		}

		private func reload(_ directory: MonitoringDirectory, token: UUID) async {
			var fresh: [MonitoringRow]?
			if commands.contains(directory.read) {
				fresh = try? await client.monitoring(directory) { self.valid(token) }
			}
			guard valid(token) else { return }
			rows[directory] = fresh
			if fresh == nil { unavailable.insert(directory) } else { unavailable.remove(directory) }
		}

		func canReview(_ action: AdministrationAction) -> Bool {
			guard enabled, !busy, current(), commands.contains(action.command), !reserved.contains(action) else {
				return false
			}
			switch action {
			case .history(let row): return rows[row.directory]?.contains(row) == true
			case .refresh(let directory): return rows[directory] != nil
			case .configuration, .database: return true
			}
		}

		func preview(_ action: AdministrationAction) {
			guard review == nil, canReview(action) else { return }
			review = Review(action: action)
		}

		func confirm(_ approval: Review) async {
			guard review?.id == approval.id else { return }
			review = nil
			let token = generation
			let action = approval.action
			guard valid(token), canReview(action) else { return }
			busy = true
			defer { busy = false }
			result = nil
			if case .history(let row) = action {
				await reload(row.directory, token: token)
				guard valid(token) else { return }
				guard rows[row.directory]?.contains(row) == true else {
					finish(.stale)
					return
				}
			}
			let outcome = await submit(action, token: token)
			guard valid(token) else { return }
			if let directory = action.directory {
				await reload(directory, token: token)
				guard valid(token) else { return }
				guard let updated = rows[directory], outcome == .accepted else {
					finish(outcome == .accepted ? .unknown : outcome)
					return
				}
				if case .history(var expected) = action {
					expected.history.toggle()
					finish(updated.contains(expected) ? .verified : .conflict)
				} else {
					finish(.refreshed)
				}
			} else {
				finish(outcome)
			}
		}

		private func submit(_ action: AdministrationAction, token: UUID) async -> Result {
			let attempt = ServerOperations.Backup()
			defer {
				if operations.backups[action]?.id == attempt.id { operations.backups[action]?.pending = false }
			}
			do {
				try await client.administer(action) {
					guard self.valid(token) else { return false }
					// Reserve at transport handoff, even if the screen disappears before the reply.
					if action.directory != nil { return true }
					guard self.operations.backups[action] == nil else { return false }
					self.operations.backups[action] = attempt
					return true
				}
				return .accepted
			} catch is UnsafeMonitoringEdit {
				commands.subtract(["edit_user", "edit_library"])
				return .stale
			} catch TautulliError.rejected, TautulliError.http(400), TautulliError.http(401), TautulliError.http(403) {
				if operations.backups[action]?.id == attempt.id { operations.backups[action] = nil }
				return .rejected
			} catch {
				return .unknown
			}
		}

		private func finish(_ outcome: Result) {
			result = outcome
			switch outcome {
			case .accepted, .verified, .refreshed: break
			default: problem = outcome
			}
		}
	}
}
