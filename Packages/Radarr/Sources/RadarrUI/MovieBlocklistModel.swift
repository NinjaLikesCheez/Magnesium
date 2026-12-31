import Foundation
import Observation
import RadarrAPI

@MainActor @Observable final class BlocklistChanges {
	var revision = UUID()
	var writing = false
}

extension BlockedRelease {
	var linkedMovieID: Int? {
		guard let movieId, movieId > 0, Int32(exactly: movieId) != nil, movie?.id == movieId else { return nil }
		return movieId
	}

	var heading: String {
		if let sourceTitle, !sourceTitle.isEmpty { return sourceTitle }
		return "Release #\(id)"
	}

	var timestamp: String {
		guard let date, let value = try? Date.ISO8601FormatStyle(includingFractionalSeconds: date.contains(".")).parse(date)
		else { return "Unknown date" }
		return value.formatted(date: .abbreviated, time: .shortened)
	}
}

extension MovieBlocklist {
	enum Scope: Equatable, Sendable { case one(Int), selected, all }

	struct Review: Identifiable, Equatable, Sendable {
		let id: UUID
		let scope: Scope
		let rows: [BlockedRelease]
	}

	@MainActor @Observable final class Model {
		let session: RadarrSession
		let movieID: Int?
		private let generation: UUID
		private let pageSize: Int
		private var revision: UUID?
		private var snapshot = UUID()
		private var requested: Set<Int>?
		private(set) var items: [BlockedRelease]?
		private(set) var selection = Set<Int>()
		private(set) var loading = false
		private(set) var changed = false
		private(set) var uncertain = false
		private(set) var remaining: Set<Int>?
		var problem: ConnectionForm.Model.Problem?
		var filter = "" {
			didSet {
				selection.removeAll()
				snapshot = UUID()
			}
		}

		init(session: RadarrSession, movieID: Int? = nil, pageSize: Int = 50) {
			self.session = session
			self.movieID = movieID
			generation = session.generation
			self.pageSize = pageSize
		}

		var stale: Bool { generation != session.generation || revision != session.blocklistChanges.revision }
		var busy: Bool { loading || session.blocklistChanges.writing }
		var visible: [BlockedRelease] {
			guard !filter.isEmpty else { return items ?? [] }
			return (items ?? []).filter { row in
				[row.heading, row.indexer, row.movie?.title, row.message].contains {
					$0?.localizedCaseInsensitiveContains(filter) == true
				}
			}
		}

		func toggle(_ id: Int) {
			guard !busy, !stale, visible.contains(where: { $0.id == id }) else { return }
			if selection.remove(id) == nil { selection.insert(id) }
			snapshot = UUID()
		}

		func review(_ scope: Scope) -> Review? {
			guard !busy, !stale, let items else { return nil }
			let rows: [BlockedRelease]
			switch scope {
			case .one(let id): rows = visible.filter { $0.id == id }
			case .selected: rows = visible.filter { selection.contains($0.id) }
			case .all:
				guard movieID == nil else { return nil }
				rows = items
			}
			guard !rows.isEmpty else { return nil }
			return Review(id: snapshot, scope: scope, rows: rows)
		}

		func load() async {
			guard !busy, generation == session.generation, !Task.isCancelled else { return }
			loading = true
			defer { loading = false }
			await refresh()
		}

		@discardableResult private func refresh() async -> Bool {
			let version = session.blocklistChanges.revision
			revision = nil
			snapshot = UUID()
			do {
				let rows = try await session.withClient { [movieID, pageSize] client in
					try await client.blocklist(movieID: movieID, pageSize: pageSize)
				}
				guard generation == session.generation, version == session.blocklistChanges.revision,
					!Task.isCancelled else { return false }
				let previous = Dictionary(uniqueKeysWithValues: (items ?? []).map { ($0.id, $0) })
				selection.formIntersection(rows.filter { previous[$0.id] == $0 }.map(\.id))
				items = rows
				revision = version
				problem = nil
				if let requested { remaining = requested.intersection(rows.map(\.id)) }
				return true
			} catch {
				guard generation == session.generation, !Task.isCancelled else { return false }
				problem = Self.problem(for: error)
				return false
			}
		}

		private static func problem(for error: any Error) -> ConnectionForm.Model.Problem {
			switch error as? RadarrError {
			case .http(404), .http(405): .unsupported
			default: ConnectionForm.Model.Problem(error)
			}
		}

		func confirm(_ review: Review) async {
			guard !Task.isCancelled, self.review(review.scope) == review else { return }
			let changes = session.blocklistChanges
			changes.writing = true
			defer { changes.writing = false }
			changed = false
			// Check identities, not just counts. A clear must still cover the entire installation.
			guard await refresh(), !Task.isCancelled, !stale, let items else { return }
			// Only a successful preflight can supersede the previous removal’s verification.
			requested = nil
			remaining = nil
			uncertain = false
			let ids = Set(review.rows.map(\.id))
			guard items.filter({ ids.contains($0.id) }) == review.rows,
				review.scope != .all || items == review.rows else {
				changed = true
				return
			}
			selection.removeAll()
			let version = changes.revision
			var rejection: ConnectionForm.Model.Problem?
			do {
				let authorized: @MainActor @Sendable () -> Bool = { changes.revision == version }
				try await session.withMutation(isCurrent: authorized) { client in
					if case .one(let id) = review.scope {
						try await client.removeBlocklistEntry(id)
					} else {
						// Never enqueue a purge that could include releases added after review.
						try await client.removeBlocklistEntries(ids)
					}
				}
			} catch is RadarrWriteError {
				uncertain = true
			} catch is CancellationError {
				// Authorization failed before dispatch; there is no removal to reconcile.
				changed = changes.revision != version
				return
			} catch {
				guard generation == session.generation else { return }
				rejection = Self.problem(for: error)
			}
			guard generation == session.generation else { return }
			requested = ids
			changes.revision = UUID()
			await refresh()
			if let rejection { problem = rejection }
		}

		var requestedCount: Int { requested?.count ?? 0 }
	}
}
