import Common
import Foundation
import Observation
import RadarrAPI

extension ProviderManagement {
	enum Action: Sendable { case save, remove, bulk, bulkRemove, sync, test, globals }
	enum Mode: String, CaseIterable { case edit = "Edit", add = "Add", bulk = "Bulk Edit", globals = "Global Settings" }

	enum Problem: VisualError {
		case unavailable, stale, rejected, uncertain
		var systemName: String { "exclamationmark.triangle" }
		var title: String {
			switch self {
			case .unavailable: "Settings unavailable"
			case .stale: "Settings changed"
			case .rejected: "Radarr rejected this change"
			case .uncertain: "Change not confirmed"
			}
		}
		var subtitle: String {
			switch self {
			case .rejected: "Check the settings, required fields and provider availability before reviewing again."
			case .uncertain: "Radarr may have applied some or all changes. Nothing was retried. Check before repeating."
			default: "Refresh to review the current settings. This discards unsaved edits."
			}
		}
	}

	struct Review: Sendable {
		let action: Action
		let item: ProviderResource?
		let bulk: ServiceProviderBulk
		let targets: [ProviderResource]
		let config: ServiceProviderConfig?
		let selection: UUID
		let syncRevision: UUID?
	}

	@Observable @MainActor final class Model {
		let checks: ProviderChecks.Model
		var kind: ProviderKind { checks.kind }
		var session: RadarrSession { checks.session }
		var mode = Mode.edit
		var bulk = ServiceProviderBulk()
		var config: ServiceProviderConfig?
		private(set) var originalConfig: ServiceProviderConfig?
		private(set) var templates: [ProviderResource] = []
		private(set) var tags: [MovieAddChoices.Tag] = []
		private(set) var review: Review?
		private(set) var problem: Problem?
		private(set) var result: String?
		private(set) var unmatched: [ProviderResource] = []
		var rss: AdministrationSync.Track<ServiceProviderSync> { session.administrationSync.rss }
		private(set) var busy = false
		private var token = UUID()
		private var tagRevision: UUID?

		init(session: RadarrSession, kind: ProviderKind) {
			checks = ProviderChecks.Model(session: session, kind: kind)
		}

		var current: Bool { checks.current && session.tagRevision == tagRevision }
		var ready: Bool { current && checks.ready && !busy && (problem == nil || problem == .rejected) }
		var selected: [ProviderResource] { checks.rows.filter { bulk.ids.contains($0.id) } }

		func switchMode(_ next: Mode) {
			guard ready, review == nil else { return }
			mode = next
			bulk = ServiceProviderBulk()
			config = originalConfig
			checks.select(nil)
			result = nil
			problem = nil
		}

		func invalidate() {
			token = UUID()
			review = nil
			checks.invalidate()
		}

		private func active(_ ticket: UUID) -> Bool {
			ticket == token && session.generation == checks.generation && !Task.isCancelled
		}

		func load() async {
			guard !busy, !checks.busy, active(token) else { return }
			let ticket = token
			busy = true
			defer { busy = false }
			review = nil
			problem = nil
			result = nil
			mode = .edit
			unmatched = []
			bulk = ServiceProviderBulk()
			tagRevision = session.tagRevision
			await checks.load()
			guard active(ticket), checks.ready else { return }
			do {
				let loaded = try await session.withClient { [kind] client in
					async let tags = client.providerTags()
					async let templates = client.providers(kind, templates: true)
					return try await (tags, templates)
				}
				guard active(ticket), current else { return }
				tags = loaded.0
				templates = loaded.1.filter { $0["id"] == .null || $0["id"] == .integer(0) }
				if kind != .notification {
					let settings = try? await session.withClient { [kind] in try await $0.providerConfig(kind) }
					guard active(ticket), current else { return }
					originalConfig = settings
					config = settings
				}
			} catch {
				if active(ticket) { problem = .unavailable }
			}
		}

		func allowed(_ action: Action) -> Bool {
			guard ready, session.adminWrite == nil else { return false }
			switch action {
			case .sync: return kind == .indexer && rss.available
			case .globals: return mode == .globals && config != originalConfig && config?.valid(for: kind) == true
			case .bulk: return mode == .bulk && bulk.valid(for: kind, rows: checks.rows)
			case .bulkRemove:
				return mode == .bulk && kind != .notification && bulk.changes.isEmpty
					&& !bulk.ids.isEmpty && Set(selected.map(\.id)) == bulk.ids
			case .remove: return mode == .edit && (checks.original?.id ?? 0) > 0
			case .test: return checks.canTest && checks.draft?.validCategories == true
			case .save:
				guard let draft = checks.draft, checks.canTest, draft.validSettings(for: kind),
					!checks.rows.contains(where: { $0.id != draft.id && $0.name.caseInsensitiveCompare(draft.name) == .orderedSame })
				else { return false }
				return draft.id == 0 ? mode == .add : mode == .edit && checks.original?.matchesReview(draft) == false
			}
		}

		private func snapshot(_ action: Action) -> Review {
			Review(action: action, item: action == .remove ? checks.original : checks.draft,
				bulk: bulk, targets: selected, config: config, selection: checks.selection,
				syncRevision: action == .sync ? rss.revision : nil)
		}

		func prepare(_ action: Action) {
			guard review == nil, allowed(action) else { return }
			problem = nil
			result = nil
			review = snapshot(action)
		}

		func cancel() { review = nil }

		func confirm() async {
			guard let pending = review, !busy else { return }
			review = nil
			guard allowed(pending.action), pending == snapshot(pending.action) else { problem = .stale; return }
			if pending.action == .test {
				guard let item = pending.item else { problem = .stale; return }
				await checks.run(.test, approved: item)
				return
			}
			let owner = UUID()
			session.adminWrite = owner
			defer { if session.adminWrite == owner { session.adminWrite = nil } }
			let ticket = token
			busy = true
			defer { busy = false }
			let rows = checks.rows
			guard await preflight(pending), active(ticket), current, session.adminWrite == owner,
				pending == snapshot(pending.action) else {
				if active(ticket) { problem = .stale }
				return
			}
			let track = rss
			var receipt: Receipt?
			do {
				receipt = try await session.withMutation(activity: session.activityRevision, isCurrent: {
					self.active(ticket) && self.current && self.session.adminWrite == owner
						&& self.snapshot(pending.action) == pending
						&& (pending.action != .sync || (self.rss === track && track.begin(pending.syncRevision, owner: owner)))
				}, { [kind] client in
					try await pending.submit(client, kind: kind, rows: rows)
				})
			} catch RadarrError.validation where pending.action != .bulkRemove {
				if pending.action == .sync { track.finish(owner, command: nil, uncertain: false) }
				if active(ticket) { problem = .rejected }
				return
			} catch {
				if pending.action == .sync {
					let uncertain = error is RadarrWriteError
					track.finish(owner, command: nil, uncertain: uncertain)
					if active(ticket), !uncertain { problem = .stale }
					return
				}
				// Even a rejected batch may have applied some removals. Only read back.
			}
			if pending.action == .sync {
				track.finish(owner, command: receipt?.sync, uncertain: receipt?.sync == nil)
				if active(ticket), session.adminWrite == owner { await track.check(session) }
				return
			}
			guard active(ticket) else { return }
			guard session.adminWrite == owner else { problem = .stale; return }
			await reconcile(pending, receipt: receipt, ticket: ticket)
		}

		private func preflight(_ pending: Review) async -> Bool {
			do {
				if pending.action == .globals {
					let fresh = try await session.withClient { [kind] in try await $0.providerConfig(kind) }
					return fresh == originalConfig
				}
				let fresh = try await session.withClient { [kind] client in
					async let rows = client.providers(kind)
					async let tags = client.providerTags()
					return try await (rows, tags)
				}
				guard fresh.1 == tags, fresh.0.elementsEqual(checks.rows, by: Self.same) else { return false }
				if pending.action == .save, let original = checks.original, original.id == 0 {
					let schemas = try await session.withClient { [kind] in try await $0.providers(kind, templates: true) }
					return schemas.contains { Self.same(original, $0) }
				}
				return true
			} catch { return false }
		}

		nonisolated private static func same(_ lhs: ProviderResource, _ rhs: ProviderResource) -> Bool {
			lhs.matchesReview(rhs)
		}

		private func reconcile(_ pending: Review, receipt: Receipt?, ticket: UUID) async {
			if pending.action == .globals {
				let fresh = try? await session.withClient { [kind] in try await $0.providerConfig(kind) }
				guard active(ticket) else { return }
				originalConfig = fresh
				config = fresh
				if receipt != nil && fresh == pending.config { result = "Global settings saved" } else { problem = .uncertain }
				return
			}
			if pending.action == .bulkRemove { bulk = ServiceProviderBulk() }
			await checks.load()
			guard active(ticket) else { return }
			guard checks.ready else {
				if pending.action == .bulkRemove { unmatched = pending.targets }
				problem = .uncertain
				return
			}
			let verified: Bool
			switch pending.action {
			case .remove:
				verified = !checks.rows.contains { $0.id == pending.item?.id }
				if verified { result = "Provider no longer listed" }
			case .bulkRemove:
				let remaining = Set(checks.rows.map(\.id))
				unmatched = pending.targets.filter { remaining.contains($0.id) }
				verified = unmatched.isEmpty
				let total = pending.targets.count
				result = "\(total - unmatched.count) of \(total) selected providers are no longer listed."
			case .bulk:
				let matched = pending.bulk.matchingIDs(in: checks.rows)
				unmatched = selected.filter { !matched.contains($0.id) }
				verified = matched == pending.bulk.ids
				result = "\(matched.count) of \(pending.bulk.ids.count) providers now match the reviewed settings."
				bulk = ServiceProviderBulk()
			case .save:
				let row = checks.rows.first { $0.id == receipt?.id }
				verified = pending.matches(row, kind: kind)
				if verified { result = "Provider saved. Radarr may mask credentials on readback." }
				mode = .edit
			default: return
			}
			if receipt == nil || !verified { problem = .uncertain }
		}
	}
}
