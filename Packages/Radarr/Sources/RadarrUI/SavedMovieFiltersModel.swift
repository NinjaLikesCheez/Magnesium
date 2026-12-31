import Common
import Foundation
import Observation
import RadarrAPI

extension SavedMovieFilters {
	@MainActor @Observable final class Model {
		enum Problem: VisualError, Identifiable {
			case load, unsupported, conflict, rejected, uncertain
			var id: Self { self }
			var title: String { "Saved Filters" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Could not refresh filters. Check the connection and try again."
				case .unsupported: "This Radarr server doesn’t support the requested saved filter operation."
				case .conflict: "Filters changed on Radarr. Review the latest names and rules before saving."
				case .rejected: "Radarr did not accept the change. Review the filter and your access."
				case .uncertain: "Change not confirmed. Close the editor and refresh before making another change."
				}
			}
		}

		private let session: RadarrSession
		private let generation: UUID
		private var token: UUID?
		private(set) var items: [MovieFilter]?
		private(set) var active: MovieFilter?
		private enum Snapshot { case current, stale, unsupported }
		private var snapshotState = Snapshot.current
		var stale: Bool { snapshotState != .current }
		var unsupported: Bool { snapshotState == .unsupported }
		private(set) var saving = false
		private(set) var unavailable = false
		private(set) var blockedDraft: UUID?
		var problem: Problem?
		var loading: Bool { token != nil }
		private var current: Bool { generation == session.generation && !Task.isCancelled }

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		func canApply(_ filter: MovieFilter) -> Bool {
			generation == session.generation && !loading && !stale && filter.supported && items?.contains(filter) == true
		}

		@discardableResult func apply(_ filter: MovieFilter?) -> Bool {
			guard generation == session.generation else { return false }
			if let filter, !canApply(filter) { return false }
			active = filter
			unavailable = false
			return true
		}

		private func install(_ list: [MovieFilter]) {
			items = list
			snapshotState = .current
			if let id = active?.id {
				active = list.first { $0.id == id && $0.supported }
				unavailable = active == nil
			}
		}

		private func loadFailed(_ error: any Error) {
			switch error as? RadarrError {
			case .http(404), .http(405): snapshotState = .unsupported
			default: snapshotState = .stale
			}
			problem = unsupported ? .unsupported : .load
		}

		func refresh() async {
			guard !saving, current else { return }
			let request = UUID()
			token = request
			defer {
				if request == token {
					if Task.isCancelled, items != nil, !stale { snapshotState = .stale }
					token = nil
				}
			}
			do {
				let list = try await session.withClient { try await $0.movieFilters() }
				guard current, token == request else { return }
				install(list)
				problem = nil
			} catch {
				guard current, token == request else { return }
				loadFailed(error)
			}
		}

		func canChange(_ draft: FilterDraft, deleting: Bool = false) -> Bool {
			guard !stale, let items, blockedDraft != draft.id, current else { return false }
			if let original = draft.original, !items.contains(original) { return false }
			if deleting { return draft.original != nil }
			guard !draft.label.isEmpty, let rules = draft.rules, !draft.conflicts(with: items) else { return false }
			return draft.label != draft.original?.label || rules != draft.original?.filters
		}

		func change(_ draft: FilterDraft, deleting: Bool = false) async -> Bool {
			guard !saving, !loading, canChange(draft, deleting: deleting) else { return false }
			saving = true
			problem = nil
			defer { saving = false }
			// No conditional PUT support. Recheck the whole resource and name immediately before dispatch.
			let snapshot: [MovieFilter]
			do {
				snapshot = try await session.withClient { try await $0.movieFilters() }
			} catch {
				if current { loadFailed(error) }
				return false
			}
			guard current else { return false }
			install(snapshot)
			guard canChange(draft, deleting: deleting) else {
				problem = .conflict
				return false
			}
			do {
				if deleting, let original = draft.original {
					try await session.withMutation { try await $0.deleteMovieFilter(original) }
					if active?.id == original.id { apply(nil) }
					install(snapshot.filter { $0.id != original.id })
				} else if let rules = draft.rules {
					let saved = try await session.withMutation {
						try await $0.saveMovieFilter(label: draft.label, rules: rules, replacing: draft.original)
					}
					if draft.original == nil && snapshot.contains(where: { $0.id == saved.id }) {
						throw RadarrWriteError.uncertain
					}
					install(snapshot.filter { $0.id != saved.id } + [saved])
					apply(saved)
				}
				return true
			} catch RadarrWriteError.uncertain {
				return await reconcile(draft, deleting: deleting, before: snapshot)
			} catch {
				guard current else { return false }
				switch error as? RadarrError {
				case .http(404) where draft.original != nil:
					// An individual filter may have disappeared after preflight.
					snapshotState = .stale
					problem = .conflict
				case .http(404), .http(405): problem = .unsupported
				default: problem = .rejected
				}
				return false
			}
		}

		private func reconcile(_ draft: FilterDraft, deleting: Bool, before: [MovieFilter]) async -> Bool {
			guard generation == session.generation else { return false }
			blockedDraft = draft.id
			snapshotState = .stale
			defer { if blockedDraft == draft.id { problem = .uncertain } }
			guard let list = try? await session.withClient({ try await $0.movieFilters() }), current else { return false }
			install(list)
			if deleting {
				guard !list.contains(where: { $0.id == draft.original?.id }) else { return false }
			} else {
				let matches = list.filter { item in
					guard item.supported, item.label == draft.label, item.filters == draft.rules else { return false }
					if let original = draft.original { return item.id == original.id }
					return !before.contains { $0.id == item.id }
				}
				guard matches.count == 1, let saved = matches.first else { return false }
				apply(saved)
			}
			blockedDraft = nil
			return true
		}
	}
}
