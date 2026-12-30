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
		private var rewindLimit: Int?
		private(set) var items: [QueueItem]?
		private(set) var nextPage: Int?
		private(set) var failedPage: Int?
		var loading: Bool { request != nil }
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

		func load(page: Int = 1) async {
			guard !Task.isCancelled, generation == session.generation, page == 1 || page == nextPage else { return }
			session.historyChanges.queue = self
			let token = UUID()
			request = token
			defer { if request == token { request = nil } }
			do {
				let result = try await session.withClient { [pageSize] client in
					try await client.queue(page: page, pageSize: pageSize)
				}
				guard request == token, generation == session.generation, !Task.isCancelled else { return }
				// Radarr rewinds an out-of-range request. Replace the returned page, not the whole queue.
				let offset = (result.page - 1) * pageSize
				var rows = Array((items ?? []).prefix(offset))
				let previous = rows.count
				var indices = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
				for item in result.records {
					if let index = indices[item.id] {
						rows[index] = item
					} else {
						indices[item.id] = rows.count
						rows.append(item)
					}
				}
				// Totals can be stale. After a rewind, revisit skipped pages once, never the failed probe.
				if page == 1 { rewindLimit = nil }
				let rewound = result.page < page
				let repeatedRewind = rewound && rewindLimit != nil
				if rewound { rewindLimit = page }
				let more = result.records.count == pageSize && rows.count > previous
					&& !repeatedRewind && result.page + 1 < (rewindLimit ?? Int.max)
				nextPage = more ? result.page + 1 : nil
				items = rows
				// A partial refresh cannot establish that the inspected download disappeared.
				if let selected {
					selectedItem = rows.first { $0.id == selected } ?? (more ? selectedItem : nil)
				}
				failedPage = nil
				problem = nil
			} catch {
				guard request == token, generation == session.generation, !Task.isCancelled else { return }
				failedPage = page
				if let failure = error as? RadarrError, failure == .http(404) || failure == .http(405) {
					problem = .unsupported
				} else {
					problem = ConnectionForm.Model.Problem(error)
				}
			}
		}
	}
}
