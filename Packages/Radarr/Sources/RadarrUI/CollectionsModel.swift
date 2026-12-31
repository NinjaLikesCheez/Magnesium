import Common
import Foundation
import Observation
import RadarrAPI

struct CollectionOptions: Sendable {
	let roots: [RootFolder]
	let choices: MovieAddChoices

	static func read(_ client: RadarrClient) async throws -> Self {
		async let roots = client.rootFolders()
		async let choices = client.movieAddChoices()
		return try await Self(roots: roots.filter(\.accessible), choices: choices)
	}

	func permits(_ plan: CollectionPlan) -> Bool {
		let changes = plan.changes
		if let path = changes.rootFolderPath, !roots.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) {
			return false
		}
		if let profile = changes.qualityProfileId, !choices.profiles.contains(where: { $0.id == profile }) { return false }
		if let tags = changes.tags, !tags.isSubset(of: choices.tags.map(\.id)) { return false }
		if plan.items.count == 1 {
			return changes.monitored != nil && changes.searchOnAdd != nil && changes.minimumAvailability != nil
				&& changes.qualityProfileId != nil && changes.rootFolderPath != nil && changes.tags != nil
		}
		return !plan.items.isEmpty && changes != CollectionChanges()
	}
}

extension CollectionsScreen {
	@MainActor @Observable final class Model {
		private weak var session: RadarrSession?
		private(set) var snapshot: CollectionSnapshot?
		private(set) var pending: CollectionPlan?
		private(set) var saving = false
		var bulkRefreshNotice = false
		private(set) var stale = false
		private var read: UUID?
		var liveRefreshBlocked: Bool { saving || read != nil }
		var problem: Problem?

		init(session: RadarrSession) { self.session = session }

		func invalidate() {
			session = nil
			read = nil
			pending = nil
			snapshot = nil
		}

		func reload() async {
			guard let session, !saving, !Task.isCancelled else { return }
			let token = UUID()
			read = token
			defer { if read == token { read = nil } }
			do {
				let value = try await session.withClient { try await CollectionSnapshot.read($0) }
				guard read == token, !Task.isCancelled else { return }
				snapshot = value
				stale = false
				problem = nil
				if let pending, pending.matches(value) {
					bulkRefreshNotice = pending.items.count > 1
					self.pending = nil
				}
			} catch {
				guard read == token, !Task.isCancelled else { return }
				stale = true
				problem = Problem(error)
			}
		}

		func dismissPending() { if !saving { pending = nil } }

		// Reserve either operation on the main actor before its first suspension.
		var canChangeCollections: Bool {
			guard let session, !saving, pending == nil, !stale else { return false }
			guard let refresh = session.commands.jobs[.refreshCollections] else { return true }
			switch refresh.state {
			case .completed, .failed, .cancelled, .rejected: return true
			default: return false
			}
		}

		func save(_ plan: CollectionPlan) async {
			guard let session, !Task.isCancelled, canChangeCollections, let snapshot,
				!plan.matches(snapshot) else { return }
			read = nil
			saving = true
			problem = nil
			defer { saving = false }
			do {
				let (current, options) = try await session.withClient { client in
					async let current = CollectionSnapshot.read(client)
					async let options = CollectionOptions.read(client)
					return try await (current, options)
				}
				guard self.session != nil, !Task.isCancelled else { return }
				self.snapshot = current
				guard plan.items.allSatisfy({ current.collection($0.tmdbId) == $0 }), options.permits(plan),
					current.candidates(plan) == snapshot.candidates(plan)
				else { problem = .changed; return }
				pending = plan
				try await session.withMutation { try await $0.updateCollections(plan.items, changes: plan.changes) }
			} catch {
				guard self.session != nil else { return }
				if !(error is RadarrWriteError) {
					pending = nil
					if !Task.isCancelled { problem = Problem(error) }
					return
				}
			}
			guard self.session != nil else { return }
			saving = false
			await reload()
		}
	}
}

extension CollectionsScreen.Model {
	enum Problem: VisualError, Identifiable {
		case changed, unavailable, unsupported, rejected, metadata
		var id: Self { self }
		var title: String { "Radarr Collections" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .changed: "Collections or options changed. Reopen the policy and review the new values."
			case .unavailable: "Couldn’t load data. Check your connection and try again."
			case .unsupported: "Collections aren’t available on this server."
			case .rejected: "Radarr rejected these settings. Check the folder and quality profile."
			case .metadata: "Radarr couldn’t find this movie. Refresh the collection and try again."
			}
		}

		init(_ error: any Error) {
			switch error as? RadarrError {
			case .http(404), .http(405): self = .unsupported
			case .validation: self = .rejected
			default: self = .unavailable
			}
		}
	}
}
