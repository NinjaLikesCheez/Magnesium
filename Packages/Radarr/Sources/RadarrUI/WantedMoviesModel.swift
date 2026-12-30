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
		private let generation: UUID
		private let pageSize: Int
		private var request: UUID?
		private var targets: [Int: String]?
		private(set) var movies: [MovieSummary]?
		private(set) var nextPage: Int?
		private(set) var failedPage: Int?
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
				nextPage = nil
				failedPage = nil
				problem = nil
				targets = nil
				selection = []
			}
		}

		init(session: RadarrSession, pageSize: Int = 50) {
			self.session = session
			self.generation = session.generation
			self.pageSize = pageSize
		}

		var libraryScope: SearchScope { .entireList(filter.source) }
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

		func load(page: Int = 1) async {
			guard generation == session.generation, !Task.isCancelled,
				page == 1 || (page == nextPage && !loading)
			else { return }
			let token = UUID()
			request = token
			defer { if request == token { request = nil } }
			do {
				let result = try await session.withClient { [filter, pageSize] client in
					try await client.wanted(filter.source, monitored: filter.monitored, page: page, pageSize: pageSize)
				}
				guard current(token) else { return }
				merge(result, requested: page)
				failedPage = nil
				problem = nil
				if result.page == 1 { targets = nil }
				if targets == nil, result.records.contains(where: { $0.qualityProfileId != nil }) {
					await loadTargets(token)
				}
			} catch {
				guard current(token), !(error is CancellationError) else { return }
				failedPage = page
				switch error as? RadarrError {
				case .http(404), .http(405): problem = .unsupported
				default: problem = ConnectionForm.Model.Problem(error)
				}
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

		private func merge(_ result: RadarrPage<MovieSummary>, requested: Int) {
			let offset = (result.page - 1) * pageSize
			var rows = Array((movies ?? []).prefix(offset))
			let previous = rows.count
			var index = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
			for movie in result.records {
				if let position = index[movie.id] {
					rows[position] = movie
				} else {
					index[movie.id] = rows.count
					rows.append(movie)
				}
			}
			let more = rows.count > previous && result.records.count == pageSize && result.page == requested
				&& offset + pageSize < result.totalRecords
			nextPage = more ? result.page + 1 : nil
			movies = rows
			if !more { selection.formIntersection(index.keys) }
		}
	}
}

extension MovieSummary {
	var wantedAvailability: String {
		isAvailable.map { $0 ? "Available" : "Not yet available" } ?? "Availability unknown"
	}

	var wantedFile: String {
		guard let filePresent else { return "File status unknown" }
		guard filePresent else { return "Missing file" }
		guard let quality = movieFile?.quality?.quality?.name, !quality.isEmpty else { return "On disk" }
		return "On disk: \(quality)"
	}
}
