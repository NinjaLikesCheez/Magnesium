import Common
import Foundation
import Observation
import RadarrAPI

extension HostAdministration {
	@MainActor @Observable final class Model {
		typealias Field = HostAdminSettings.Field
		enum Problem: VisualError, Identifiable {
			case load, rejected, uncertain, key
			var id: Self { self }
			var systemName: String { "exclamationmark.triangle" }
			var title: String { "Radarr Administration" }
			var subtitle: String {
				switch self {
				case .load: "Could not read host settings. Check your connection or server version."
				case .rejected: "Check the settings in Radarr. Reload before reviewing another change."
				case .uncertain: "The change may have taken effect. Check Radarr before reloading or repairing access."
				case .key: "The reset may have taken effect. Check the key in Radarr and repair access. Do not reset again."
				}
			}
		}

		let session: RadarrSession
		private let generation: UUID
		private(set) var settings: HostAdminSettings?
		private(set) var edits: [Field: String] = [:]
		private(set) var busy = false
		private(set) var notice: String?
		var problem: Problem?
		private(set) var stale = false

		// A reset can outlive the screen. Share only its generation marker between
		// editors of this session; drop it when the session is released or replaced.
		private static let resets = NSMapTable<RadarrSession, NSUUID>(
			keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
		var needsKey: Bool { Self.resets.object(forKey: session) == generation as NSUUID }
		var current: Bool { generation == session.generation && session.isConfigured }
		var available: Bool { current && !busy && session.adminWrite == nil && !needsKey }
		var changes: [Field] { Field.allCases.filter { edits[$0] != nil } }
		var canSave: Bool { available && !stale && settings?.allows(edits) == true }
		var canRotate: Bool { available && !stale && settings != nil && edits.isEmpty }

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		func edit(_ field: Field, _ text: String) {
			guard available, !stale, let value = settings?[field] else { return }
			edits[field] = value.utf8.elementsEqual(text.utf8) ? nil : text
			notice = nil
		}

		func load() async {
			guard available else { return }
			busy = true
			defer { busy = false }
			problem = nil
			do {
				let snapshot = try await session.withClient { try await $0.hostSettings() }
				guard current, !needsKey, !Task.isCancelled else { return }
				settings = snapshot
				edits = [:]
				stale = false
				notice = nil
			} catch {
				guard current, !Task.isCancelled else { return }
				stale = true
				problem = .load
			}
		}

		func save() async {
			guard canSave, let settings else { return }
			let token = reserve()
			defer { release(token) }
			do {
				try await session.withMutation(isCurrent: { self.owns(token) }, { [edits] client in
					try await client.updateHost(settings, edits: edits)
				})
				guard owns(token) else { return }
				notice = "Radarr accepted the settings. Reload to check them after any required restart."
				edits = [:]
				self.settings = nil
			} catch {
				guard owns(token) else { return }
				problem = error as? RadarrError == .validation ? .rejected : .uncertain
				notice = problem?.subtitle
			}
		}

		func rotate() async {
			guard canRotate else { return }
			let token = reserve()
			defer { release(token) }
			Self.resets.setObject(generation as NSUUID, forKey: session)
			do {
				try await session.withMutation(isCurrent: { self.owns(token) }, { try await $0.resetAPIKey() })
				guard owns(token) else { return }
				notice = "Reset request accepted. Wait for Radarr to finish before entering the new key."
			} catch {
				guard owns(token) else { return }
				problem = .key
			}
		}

		private func reserve() -> UUID {
			let token = UUID()
			session.adminWrite = token
			busy = true
			stale = true
			problem = nil
			notice = nil
			return token
		}

		private func owns(_ token: UUID) -> Bool { current && session.adminWrite == token }

		private func release(_ token: UUID) {
			if session.adminWrite == token { session.adminWrite = nil }
			busy = false
		}
	}
}
