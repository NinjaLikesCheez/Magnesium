import Common
import Foundation
import Observation
import RadarrAPI

extension TagManager {
	struct Snapshot: Identifiable {
		let id = UUID()
		let catalog: TagCatalog
		var tags: [MovieAddChoices.Tag] { catalog.tags }
		var details: [TagDetails] { catalog.details }
		var rules: [TagRule] { catalog.rules }
		var schema: [TagCondition] { catalog.schema }

		func usage(_ id: Int) -> [(String, Set<Int>)]? {
			guard let detail = catalog.references(id) else { return nil }
			return [
				("Movies", detail.movieIds), ("Indexers", detail.indexerIds), ("Download clients", detail.downloadClientIds),
				("Automatic rules", catalog.ruleIDs(using: id)), ("Notifications", detail.notificationIds),
				("Delay profiles", detail.delayProfileIds), ("Release profiles", detail.releaseProfileIds),
				("Import lists", detail.importListIds),
			].filter { !$0.1.isEmpty }
		}

		func permits(_ change: TagChange) -> Bool {
			switch change {
			case .tag(let id, let label):
				return (id == nil || tags.contains { $0.id == id }) && !label.isEmpty
					&& label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
					&& !tags.contains { $0.label.lowercased() == label.lowercased() }
			case .removeTag(let id): return usage(id)?.isEmpty == true
			case .removeRule(let id): return rules.contains { $0.id == id }
			case .rule(let rule):
				return (rule.id == 0 || rules.contains { $0.id == rule.id && $0 != rule })
					&& !rules.contains { $0.id != rule.id && $0.name.lowercased() == rule.name.lowercased() }
					&& rule.isValid(available: Set(tags.map(\.id)))
			}
		}
	}

	@MainActor @Observable final class Model {
		enum Problem: VisualError, Identifiable {
			case load, unsupported, changed, inUse, rejected, uncertain
			var id: Self { self }
			var title: String { "Tags" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Could not refresh tags. Check your connection and try again."
				case .unsupported: "This installation doesn’t support tag management."
				case .changed: "Tags or references changed. Close the editor and review the latest values."
				case .inUse: "Radarr reports this tag is in use. Review its references before removing it."
				case .rejected: "Radarr rejected this change. Check the values and your access."
				case .uncertain: "Change not confirmed. Refresh and review the server state. Nothing will be sent again."
				}
			}
		}

		private weak var session: RadarrSession?
		private let generation: UUID
		private(set) var snapshot: Snapshot?
		private(set) var stale = false
		private(set) var busy = false
		private(set) var uncertain = false
		var problem: Problem?

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		private var current: Bool { generation == session?.generation && !Task.isCancelled }

		func refresh() async {
			guard current, !busy, let session else { return }
			busy = true
			defer { busy = false }
			_ = await read(session)
		}

		private func read(_ session: RadarrSession) async -> TagCatalog? {
			stale = true
			let revision = session.tagRevision
			do {
				let catalog = try await session.withClient { try await $0.tagCatalog() }
				guard current else { return nil }
				guard revision == session.tagRevision else {
					problem = .changed
					return nil
				}
				snapshot = Snapshot(catalog: catalog)
				stale = false
				problem = nil
				return catalog
			} catch {
				guard current else { return nil }
				switch error as? RadarrError {
				case .http(404), .http(405): problem = .unsupported
				default: problem = .load
				}
				return nil
			}
		}

		func acknowledge() {
			guard !busy, !stale else { return }
			uncertain = false
		}

		func canSubmit(_ change: TagChange, from review: Snapshot) -> Bool {
			current && !busy && !stale && !uncertain && snapshot?.id == review.id && review.permits(change)
		}

		func submit(_ change: TagChange, from review: Snapshot) async -> Bool {
			guard canSubmit(change, from: review), let session else { return false }
			busy = true
			defer { busy = false }
			let revision = session.tagRevision
			guard let fresh = await read(session), current else { return false }
			guard fresh == review.catalog, revision == session.tagRevision else {
				problem = .changed
				return false
			}
			var returnedID: Int?
			do {
				returnedID = try await session.withMutation(
					isCurrent: { session.tagRevision == revision }, { try await $0.changeTag(change) })
			} catch RadarrError.http(404) where change.isCreation {
				// The POST may have persisted before the server failed to return the new resource.
			} catch RadarrWriteError.uncertain {
				// Only a read can establish the outcome. Never retry a mutation.
			} catch {
				guard current else { return false }
				if error as? RadarrError == .validation, session.tagRevision == revision {
					// The identical preflight still backs this draft; allow an explicit correction.
					snapshot = review
					problem = .rejected
				} else if case .removeTag = change, error as? RadarrError == .http(409) {
					_ = await read(session)
					problem = .inUse
				} else {
					problem = error is CancellationError ? .changed : .rejected
				}
				return false
			}
			uncertain = true
			stale = true
			guard current, let after = await read(session), change.matches(after, before: fresh, returnedID: returnedID)
			else {
				problem = .uncertain
				return false
			}
			uncertain = false
			return true
		}
	}
}
