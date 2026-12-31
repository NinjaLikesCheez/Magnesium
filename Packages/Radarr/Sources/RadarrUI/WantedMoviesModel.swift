import Foundation
import Observation
import RadarrAPI

extension WantedMovies {
	struct Filter: Hashable, Sendable {
		var source = WantedSource.missing
		var monitored = true
	}

	/// Explicit movie IDs never imply a library-wide search, even if every loaded row is selected.
	enum SearchScope: Equatable {
		case movies([Int])
		case entireList(WantedSource)
	}

	@MainActor @Observable final class Model {
		let session: RadarrSession
		let edits: MovieEdits
		private let generation: UUID
		private let pageSize: Int
		private var request: UUID?
		private var searchRevision: UUID?
		private var fileRevision: UUID?
		private var targets: [Int: String]?
		private(set) var movies: [MovieSummary]?
		private(set) var nextPage: Int?
		private(set) var failedPage: Int?
		private var totalRecords = 0
		var problem: ConnectionForm.Model.Problem?
		var destination: Int?
		var selection: Set<Int> = []
		var loading: Bool { request != nil }
		// Rows can outlive a cancelled profile request. Keep retry available until profiles arrive.
		var targetsUnavailable: Bool {
			!loading && targets == nil && movies?.contains(where: { $0.qualityProfileId != nil }) == true
		}
		var covers: MovieCovers? { generation == session.generation ? session.covers : nil }
		var filter = Filter() {
			didSet {
				guard filter != oldValue else { return }
				request = nil
				movies = nil
				searchRevision = nil
				nextPage = nil
				failedPage = nil
				totalRecords = 0
				problem = nil
				targets = nil
				selection = []
			}
		}

		init(session: RadarrSession, pageSize: Int = 50) {
			self.session = session
			edits = session.edits
			self.generation = session.generation
			self.pageSize = pageSize
		}

		var libraryScope: SearchScope { .entireList(filter.source) }
		var librarySearch: AutomaticSearch? {
			guard generation == session.generation else { return nil }
			return AutomaticSearch(libraryScope, commands: session.commands)
		}

		var selectedSearch: AutomaticSearch? {
			guard let selectionScope, let movies else { return nil }
			return AutomaticSearch(selectionScope, commands: session.commands, movies: movies)
		}

		var selectionScope: SearchScope? {
			guard !selection.isEmpty, generation == session.generation, let movies else { return nil }
			let ids = movies.map(\.id).filter(selection.contains)
			return ids.count == selection.count ? .movies(ids) : nil
		}

		func toggleSelection(_ id: Int) {
			guard generation == session.generation, movies?.contains(where: { $0.id == id }) == true else { return }
			if !selection.insert(id).inserted { selection.remove(id) }
		}

		func target(for movie: MovieSummary) -> String? {
			movie.qualityProfileId.flatMap { targets?[$0] }
		}

		var needsSearchRefresh: Bool { searchRevision != session.commands.refreshID || fileRevision != edits.fileRevision }

		func refreshAfterSearch() async {
			guard needsSearchRefresh else { return }
			await load()
		}

		func refreshVisible() async {
			guard !loading else { return }
			await load(window: visiblePages(count: movies?.count, pageSize: pageSize))
		}

		func load(page: Int = 1, window: Int = 1) async {
			guard generation == session.generation, !Task.isCancelled,
				page == 1 || (page == nextPage && !loading && !needsSearchRefresh)
			else { return }
			let token = UUID()
			let revision = session.commands.refreshID
			let files = edits.fileRevision
			let pageSize = self.pageSize * window
			request = token
			defer { if request == token { request = nil } }
			var rebuilding = false
			do {
				var limit = page
				var page = page
				var total = totalRecords
				var rows = page == 1 ? [] : (movies ?? [])
				var indices = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
				var lastRebuiltIDs: [Int] = []
				var more = false
				while true {
					let result = try await fetch(page: page, pageSize: pageSize)
					guard current(token) else { return }
					let rewound = result.page < page
					let shifted = page > 1 && (rewound || result.totalRecords < total)
					total = result.totalRecords
					// Imports shift the prefix even when the requested page still exists.
					if shifted, !rebuilding {
						rebuilding = true
						if rewound { limit -= 1 }
						(page, rows, indices) = (1, [], [:])
						if result.page != 1 { continue }
					} else if shifted {
						// An exact multiple can repeat the last full page. Never restart a rebuild.
						guard result.page == page - 1, result.records.map(\.id) == lastRebuiltIDs,
							total == result.page * pageSize, rows.count == total
						else { throw RadarrError.invalidResponse }
						more = false
						break
					}
					let previous = rows.count
					merge(result.records, into: &rows, indices: &indices)
					guard rows.count > previous || rows.count >= total else { throw RadarrError.invalidResponse }
					more = result.records.count == pageSize && page * pageSize < total
					guard more, page < limit else { break }
					lastRebuiltIDs = result.records.map(\.id)
					page += 1
				}
				// A shifted prefix can leave hidden IDs blocking the surviving selection.
				if rebuilding || total < totalRecords || !more { selection.formIntersection(indices.keys) }
				totalRecords = total
				movies = rows
				if page == 1 { (searchRevision, fileRevision) = (revision, files) }
				nextPage = more ? page + window : nil
				failedPage = nil
				problem = nil
				if page == 1 || rebuilding { targets = nil }
				if targets == nil, rows.contains(where: { $0.qualityProfileId != nil }) {
					await loadTargets(token)
				}
			} catch {
				guard current(token), !(error is CancellationError) else { return }
				failedPage = rebuilding ? 1 : page
				if page == 1 { (searchRevision, fileRevision) = (revision, files) }
				switch error as? RadarrError {
				case .http(404), .http(405): problem = .unsupported
				default: problem = ConnectionForm.Model.Problem(error)
				}
			}
		}

		private func fetch(page: Int, pageSize: Int) async throws -> RadarrPage<MovieSummary> {
			try Task.checkCancellation()
			return try await session.withClient { [filter] client in
				try await client.wanted(filter.source, monitored: filter.monitored, page: page, pageSize: pageSize)
			}
		}

		private func current(_ token: UUID) -> Bool {
			request == token && generation == session.generation && !Task.isCancelled
		}

		func retryTargets() async {
			guard generation == session.generation, !Task.isCancelled, targetsUnavailable else { return }
			let token = UUID()
			request = token
			defer { if request == token { request = nil } }
			await loadTargets(token)
		}

		private func loadTargets(_ token: UUID) async {
			let profiles = try? await session.withClient { try await $0.wantedProfiles() }
			guard current(token), let profiles else { return }
			var updated: [Int: String] = [:]
			for profile in profiles where profile.id > 0 { updated[profile.id] = profile.target }
			targets = updated
		}

		private func merge(_ records: [MovieSummary], into rows: inout [MovieSummary], indices: inout [Int: Int]) {
			for movie in records {
				if let position = indices[movie.id] {
					rows[position] = movie
				} else {
					indices[movie.id] = rows.count
					rows.append(movie)
				}
			}
		}
	}
}

extension MovieSummary {
	var wantedAvailability: String {
		isAvailable.map { $0 ? "Available" : "Not yet available" } ?? "Availability unknown"
	}

	@MainActor func wantedFile(edits: MovieEdits) -> String {
		guard !edits.locationUnverified(id) else { return "Location unverified" }
		guard let filePresent else { return "File status unknown" }
		guard filePresent else { return "Missing file" }
		guard let quality = movieFile?.quality?.quality?.name, !quality.isEmpty else { return "On disk" }
		return "On disk: \(quality)"
	}
}
