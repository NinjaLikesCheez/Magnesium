import Foundation
import Observation
import RadarrAPI

extension MovieQueue {
	struct Options: Equatable {
		enum Filter { case all, attention, delayed, unmatched }
		var filter = Filter.all
		var byTitle = false
		var ascending = true

		func visible(_ items: [QueueItem]) -> [QueueItem] {
			var rows = items.filter { row in
				switch filter {
				case .all: true
				case .attention: row.needsAttention
				case .delayed: row.status == "delay"
				case .unmatched: row.matchedID == nil
				}
			}
			if byTitle { rows.sort { $0.heading.localizedStandardCompare($1.heading) == .orderedAscending } }
			if !ascending { rows.reverse() }
			return rows
		}
	}

	@Observable @MainActor final class Model {
		let session: RadarrSession
		private let generation: UUID
		private let pageSize: Int
		private var request: UUID?
		private var searchRevision: UUID?
		private var pendingActivity: UUID?
		private(set) var items: [QueueItem]?
		private(set) var nextPage: Int?
		private(set) var failedPage: Int?
		var loading: Bool { request != nil }
		var reviewing = false
		var current: Bool { generation == session.generation && !Task.isCancelled }
		private(set) var selectedItem: QueueItem?
		var selected: Int? {
			didSet {
				if selected != oldValue { selectedItem = items?.first { $0.id == selected } }
			}
		}
		var options = Options()
		var problem: ConnectionForm.Model.Problem?
		var covers: MovieCovers? { generation == session.generation ? session.covers : nil }

		init(session: RadarrSession, pageSize: Int = 50) {
			self.session = session
			generation = session.generation
			self.pageSize = pageSize
		}

		var needsSearchRefresh: Bool { searchRevision != session.commands.refreshID }

		var activityItems: [QueueItem]? {
			guard current, !reviewing, !loading, failedPage == nil, !needsSearchRefresh,
				pendingActivity == nil else { return nil }
			return items
		}

		// Invalidate synchronously, before the writer starts its concurrent read-back.
		func invalidateActivity() {
			pendingActivity = UUID()
			request = nil
			failedPage = 1
		}

		func finishReview() async {
			reviewing = false
			if pendingActivity != nil || needsSearchRefresh { await load() }
		}

		func refreshAfterSearch() async {
			guard !reviewing, needsSearchRefresh else { return }
			await load()
		}

		func load(page: Int = 1) async {
			guard current, !reviewing,
				page == 1 || (page == nextPage && !needsSearchRefresh && pendingActivity == nil)
			else {
				if current, reviewing, page == 1 { invalidateActivity() }
				return
			}
			session.historyChanges.queue = self
			let token = UUID()
			let revision = session.commands.refreshID
			request = token
			defer { if request == token { request = nil } }
			var rebuilding = false
			do {
				var number = page
				var rows = page == 1 ? [] : (items ?? [])
				var indices = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
				var more = false
				var lastRebuiltIDs: [Int] = []
				while true {
					let result = try await session.withClient { [pageSize, number] client in
						try await client.queue(page: number, pageSize: pageSize)
					}
					guard request == token, generation == session.generation, !Task.isCancelled else { return }
					// A deletion can shift every page. Rebuild once, never probing the same boundary again.
					if result.page < number {
						if rebuilding, result.page != 1 {
							// A full final page can be returned again for the next probe.
							guard result.page == number - 1, result.records.map(\.id) == lastRebuiltIDs else {
								throw RadarrError.invalidResponse
							}
							break
						}
						rows.removeAll()
						indices.removeAll()
						if !rebuilding { number = 1 }
						rebuilding = true
						if result.page != 1 { continue }
					}
					let previous = rows.count
					for item in result.records {
						if let index = indices[item.id] {
							rows[index] = item
						} else {
							indices[item.id] = rows.count
							rows.append(item)
						}
					}
					let advanced = result.records.count == pageSize && rows.count > previous
					more = !rebuilding && advanced
					guard rebuilding, advanced, result.page == number, number + 1 < page else { break }
					lastRebuiltIDs = result.records.map(\.id)
					number += 1
				}
				nextPage = more ? page + 1 : nil
				items = rows
				if page == 1 { searchRevision = revision }
				// A partial refresh cannot establish that the inspected download disappeared.
				if let selected {
					selectedItem = rows.first { $0.id == selected } ?? (more ? selectedItem : nil)
				}
				failedPage = nil
				pendingActivity = nil
				problem = nil
			} catch {
				guard request == token, generation == session.generation, !Task.isCancelled else { return }
				recordFailure(error, page: rebuilding ? 1 : page, revision: page == 1 ? revision : nil)
			}
		}

		private func recordFailure(_ error: any Error, page: Int, revision: UUID?) {
			failedPage = page
			if let revision { searchRevision = revision }
			if let failure = error as? RadarrError, failure == .http(404) || failure == .http(405) {
				problem = .unsupported
			} else {
				problem = ConnectionForm.Model.Problem(error)
			}
		}

		// GET by ID isn't implemented. Ask for a single coherent snapshot rather than
		// inferring absence from a partial list or stitching together shifting pages.
		func actionSnapshot() async throws -> [Int: QueueItem]? {
			guard generation == session.generation, reviewing, !loading else { throw CancellationError() }
			// A cancelled or failed reconciliation must leave a retry affordance after dismissal.
			failedPage = 1
			let size = max(items?.count ?? 0, pageSize)
			let activity = pendingActivity
			// A full snapshot covers searches completed before the read, not during it.
			let revision = session.commands.refreshID
			let rows = try await session.withClient { client in
				var page = try await client.queue(page: 1, pageSize: size)
				if page.totalRecords > size, page.totalRecords <= 10_000 {
					page = try await client.queue(page: 1, pageSize: page.totalRecords)
				}
				// QueueController resolves tracked entries by download ID, not just queue ID.
				let downloads = page.records.compactMap(\.downloadId).filter { !$0.isEmpty }
				guard page.records.count == page.totalRecords, Set(downloads).count == downloads.count,
					Set(page.records.map(\.id)).count == page.records.count else { throw RadarrError.invalidResponse }
				return page.records
			}
			guard current else { throw CancellationError() }
			// A superseded snapshot can neither authorize a write nor establish its outcome.
			guard activity == pendingActivity, revision == session.commands.refreshID else { return nil }
			pendingActivity = nil
			searchRevision = revision
			items = rows
			nextPage = nil
			failedPage = nil
			problem = nil
			selectedItem = rows.first { $0.id == selected }
			return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
		}
	}
}
