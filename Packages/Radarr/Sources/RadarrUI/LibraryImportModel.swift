import Common
import Foundation
import Observation
import RadarrAPI

extension RadarrSession {
	func hasPendingAddition(_ id: Int) -> Bool {
		additions[id] != nil || libraryImports.values.contains(id)
	}

	// An ordinary add needs only ownership. An import also needs the exact server folder.
	@discardableResult func reconcileAddition(_ id: Int, attempt: MovieReservations.Attempt, saved: MovieSummary) -> Bool {
		guard additions.attempts[id] === attempt, saved.tmdbId == id else { return false }
		if libraryImports.values.contains(id) {
			guard attempt.phase == .uncertain, let path = saved.path, libraryImports[Data(path.utf8)] == id else {
				return false
			}
			edits.importingRoots[id] = nil
			libraryImports[Data(path.utf8)] = nil
		}
		additions.release(id, attempt: attempt, confirmation: .owned(saved.id))
		return true
	}
}

extension LibraryImport {
	struct Row: Identifiable, Equatable, Sendable {
		let rootID: Int
		let name: String
		let path: String
		var id: Data { Data(path.utf8) }
		var rootUse: MovieEdits.RootUse {
			.init(id: rootID, tree: .init(downloadID: nil, paths: [path]))
		}
	}

	struct Inventory: Sendable {
		var rows: [Row] = []
		var profiles: [MovieAddChoices.Profile] = []
		var existing = Set<Int>()
		var mapped: [Data: MovieSummary] = [:]
		var incomplete = false

		init() {}

		init(client: RadarrClient) async throws {
			async let roots = client.rootFolders()
			async let library = client.movies()
			profiles = try await client.movieProfiles()
			for movie in try await library {
				guard let id = movie.tmdbId, id > 0 else { throw RadarrError.invalidResponse }
				existing.insert(id)
				if let path = movie.path { mapped[Data(path.utf8)] = movie }
			}
			var seen = Set<Data>()
			for root in try await roots {
				guard root.accessible, let folders = root.unmappedFolders else {
					incomplete = true
					continue
				}
				for folder in folders {
					guard let path = folder.path, !path.utf8.contains(0), path.contains(where: { !$0.isWhitespace }) else {
						incomplete = true
						continue
					}
					let row = Row(rootID: root.id, name: folder.name ?? folder.relativePath ?? path, path: path)
					if mapped[row.id] == nil, seen.insert(row.id).inserted { rows.append(row) }
				}
			}
		}
	}

	@Observable @MainActor final class Model {
		let session: RadarrSession
		private let generation: UUID
		private var inventory = Inventory()
		private(set) var selected: [Data: LookupMovie] = [:]
		private(set) var busy = false
		private(set) var stale = true
		private var lastBatch: [Data: Int] = [:]
		private var confirmedIDs = Set<Int>()
		var submitted: Int { lastBatch.count }
		var confirmed: Int { confirmedIDs.count }
		var problem: Problem?
		var profile: MovieAddChoices.Profile?
		var availability = MovieAvailability.released
		var monitored = false

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		var rows: [Row] { inventory.rows }
		var profiles: [MovieAddChoices.Profile] { inventory.profiles }
		var incomplete: Bool { inventory.incomplete }
		var pendingCount: Int { session.libraryImports.count }
		var ready: Bool { !busy && !stale && session.generation == generation }
		var canSubmit: Bool {
			ready && selectionAvailable()
		}

		private func selectionAvailable(owners: [Int: RadarrSession.MovieReservations.Attempt] = [:]) -> Bool {
			guard let profile, profiles.contains(profile), !selected.isEmpty,
				session.edits.removal?.allowsImport(paths: selected.keys) != false else { return false }
			guard rows.allSatisfy({ selected[$0.id] == nil || session.edits.allowsLibraryImport($0.rootUse) })
			else { return false }
			let paths = selected.keys.map { String(data: $0, encoding: .utf8) }
			guard !session.edits.overlapsMove(.init(downloadID: nil, paths: paths)) else { return false }
			let ids = Set(selected.values.map(\.tmdbId))
			return ids.count == selected.count && ids.allSatisfy { restriction($0, owner: owners[$0]) == nil }
				&& selected.keys.allSatisfy { session.libraryImports[$0] == nil }
		}

		func restriction(_ id: Int) -> String? { restriction(id, owner: nil) }

		private func restriction(_ id: Int, owner: RadarrSession.MovieReservations.Attempt?) -> String? {
			if session.edits.isRemoving(tmdbID: id) { return "Removal pending" }
			if inventory.existing.contains(id) { return "Already in library" }
			if session.exclusions[id] != nil { return "Exclusion pending in Discover" }
			if session.additions.attempts[id] !== owner || session.libraryImports.values.contains(id) {
				return "Addition pending"
			}
			return nil
		}

		func choose(_ movie: LookupMovie?, for row: Row) {
			guard ready, rows.contains(row), session.libraryImports[row.id] == nil else { return }
			selected[row.id] = movie
		}

		func lookup(_ query: MovieLookupQuery) async throws -> [LookupMovie] {
			guard ready else { throw CancellationError() }
			return try await session.withClient { try await $0.lookupMovies(query) }
		}

		func scan() async {
			guard !busy, generation == session.generation else { return }
			busy = true
			defer { busy = false }
			problem = nil
			await refresh()
		}

		private func refresh() async {
			stale = true
			let activity = session.activityRevision
			do {
				// Only attempts already uncertain when this read began can consume its evidence.
				let pending = session.libraryImports.compactMapValues { session.additions.pending($0) }
				let result = try await session.withClient { try await Inventory(client: $0) }
				guard generation == session.generation, !Task.isCancelled else { return }
				guard activity == session.activityRevision else {
					problem = .changed
					return
				}
				inventory = result
				for (path, id) in lastBatch where result.mapped[path]?.tmdbId == id { confirmedIDs.insert(id) }
				let paths = Set(rows.map(\.id))
				selected = selected.filter { paths.contains($0.key) }
				if let profile, !profiles.contains(profile) { self.profile = nil }
				for (path, attempt) in pending {
					guard let id = session.libraryImports[path], let saved = result.mapped[path] else { continue }
					session.reconcileAddition(id, attempt: attempt, saved: saved)
				}
				stale = false
			} catch {
				guard generation == session.generation, !Task.isCancelled else { return }
				problem = activity == session.activityRevision ? Problem(error) : .changed
			}
		}

		func submit() async {
			guard canSubmit, let profile else { return }
			busy = true
			defer { busy = false }
			problem = nil
			let batch = selected
			let activity = session.activityRevision
			let chosen = rows.filter { batch[$0.id] != nil }
			let items = chosen.compactMap { row -> LibraryImportItem? in
				guard let movie = batch[row.id] else { return nil }
				return LibraryImportItem(
					tmdbId: movie.tmdbId, path: row.path, qualityProfileId: profile.id,
					minimumAvailability: availability, monitored: monitored)
			}
			// canSubmit checked that all IDs are distinct and free. Claim them before inventory reads.
			let ids = batch.values.map(\.tmdbId)
			let attempts = Dictionary(uniqueKeysWithValues: ids.map { ($0, session.additions.reserve($0)) })
			let edits = session.edits
			for row in chosen {
				if let movie = batch[row.id] { edits.importingRoots[movie.tmdbId] = row.rootUse }
			}
			defer {
				// release checks identity and keeps uncertain attempts for exact-path readback.
				for (id, attempt) in attempts where session.additions.attempts[id] === attempt {
					if !session.libraryImports.values.contains(id) { edits.importingRoots[id] = nil }
					session.additions.release(id, attempt: attempt)
				}
			}
			await refresh()
			guard !stale, !Task.isCancelled, generation == session.generation else { return }
			guard activity == session.activityRevision, selected == batch, self.profile == profile,
				chosen.allSatisfy(rows.contains), selectionAvailable(owners: attempts)
			else {
				// A scan that dropped a selection must not silently submit the remainder.
				if selected != batch { stale = true }
				problem = .changed
				return
			}
			for (path, movie) in batch { session.libraryImports[path] = movie.tmdbId }
			selected.removeAll()
			lastBatch = batch.mapValues(\.tmdbId)
			confirmedIDs.removeAll()
			var uncertain = false
			do {
				confirmedIDs = try await session.withMutation(activity: activity, isCurrent: {
					chosen.allSatisfy { edits.allowsLibraryImport($0.rootUse) }
				}, { try await $0.importLibrary(items) })
				uncertain = confirmedIDs.count != batch.count
			} catch {
				uncertain = error is RadarrWriteError
				if !uncertain { problem = Problem(error, writing: true) }
			}
			guard generation == session.generation else { return }
			for (path, movie) in batch {
				let id = movie.tmdbId
				guard let attempt = attempts[id], session.additions.attempts[id] === attempt,
					session.libraryImports[path] == id else { continue }
				if uncertain && !confirmedIDs.contains(id) {
					session.additions.markUncertain(id, attempt: attempt)
				} else {
					session.additions.release(id, attempt: attempt)
					edits.importingRoots[id] = nil
					session.libraryImports[path] = nil
				}
			}
			session.recordActivity(.movie)
			await refresh()
		}
	}

	enum Problem: VisualError, Identifiable {
		case unavailable, unsupported, changed, rejected
		var id: Self { self }
		var systemName: String { "folder.badge.questionmark" }
		var title: String {
			switch self {
			case .unavailable: "Can’t load library data"
			case .unsupported: "Library import unavailable"
			case .changed: "Library or profile changed"
			case .rejected: "Radarr declined the import"
			}
		}
		var subtitle: String {
			switch self {
			case .unsupported: "Check the Radarr version and your access."
			case .unavailable: "Check the connection and try again."
			default: "Review your matches and quality profile before importing."
			}
		}
		init(_ error: any Error, writing: Bool = false) {
			switch error as? RadarrError {
			case .http(404), .http(405): self = .unsupported
			default: self = writing ? .rejected : .unavailable
			}
		}
	}
}
