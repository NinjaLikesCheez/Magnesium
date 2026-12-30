import Common
import Foundation
import Observation
import RadarrAPI

extension QueueItem {
	var isTransferEvidence: Bool { status != "delay" && status != "downloadClientUnavailable" }
}

/// One claim per cache key across interactive search and RSS, scoped to a connection generation.
@MainActor @Observable final class ReleaseGrabs {
	@MainActor @Observable final class Attempt {
		enum State { case sending, accepted, uncertain }
		let selection: ReleaseReview.Confirmation
		var state = State.sending
		var checking = false
		var queueMatch: Bool?
		var historyMatch: Bool?

		init(_ selection: ReleaseReview.Confirmation) { self.selection = selection }
	}

	var attempts: [ReleaseResult.ID: Attempt] = [:]
	var pushes: [ExternalRelease.Identity: ReleasePush.Attempt] = [:]
	var epoch = UUID()
	private var searches = 0

	// RSS and movie searches overwrite the same server cache before we receive the response.
	// Overlapping responses cannot establish which mapping won. Allow inspection, not grabs.
	func beginSearch() -> UUID? {
		epoch = UUID()
		searches += 1
		return searches == 1 ? epoch : nil
	}

	func endSearch() { searches -= 1 }
}

extension ReleaseReview {
	enum Problem: VisualError {
		case grabRejected
		case connection(ConnectionForm.Model.Problem)

		var title: String { "Release review" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .grabRejected: "Radarr couldn’t get this release from the indexer. Choose another release."
			case .connection(let problem): problem.subtitle
			}
		}
	}

	struct Confirmation: Equatable, Identifiable {
		let id: UUID
		let movieID: Int
		let movie, release, indexer: String
		let overriding: Bool
	}

	@MainActor @Observable final class Model {
		private weak var browser: ReleaseBrowser.Model?
		private let session: RadarrSession
		private let generation: UUID
		private let searchEpoch: UUID?
		private var token = UUID()
		let row: ReleaseResult
		private(set) var movies: [MovieSummary]?
		private(set) var loading = false
		var problem: Problem?
		private(set) var declined = false
		var movieID: Int? {
			didSet {
				overrideRejection = false
				token = UUID()
			}
		}
		var overrideRejection = false { didSet { token = UUID() } }
		var needsOverride: Bool { row.isRejected || row.approved != true || row.downloadAllowed == false }
		var expired: Bool { searchEpoch != session.grabs.epoch }
		var attempt: ReleaseGrabs.Attempt? {
			generation == session.generation ? session.grabs.attempts[row.id] : nil
		}
		var current: Bool {
			guard let browser else { return false }
			return generation == session.generation && browser.review === self && !browser.loading && !browser.isStale
		}

		init(browser: ReleaseBrowser.Model, row: ReleaseResult) {
			self.browser = browser
			session = browser.session
			generation = browser.generation
			searchEpoch = browser.searchEpoch
			self.row = row
		}

		func loadMovies() async {
			guard current, !expired, !loading, attempt == nil, movies == nil else { return }
			loading = true
			problem = nil
			defer { loading = false }
			do {
				let library = try await session.withClient { try await $0.movies() }
				guard current, !Task.isCancelled else { return }
				movies = library
				movieID = library.first { $0.id == row.mappedMovieId }?.id
			} catch {
				guard current, !Task.isCancelled else { return }
				problem = .connection(ConnectionForm.Model.Problem(error))
			}
		}

		var confirmation: Confirmation? {
			guard current, !expired, !declined, attempt == nil, !needsOverride || overrideRejection,
				let movieID, row.canTarget(movieID), let target = movies?.first(where: { $0.id == movieID }),
				let title = row.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				let source = row.indexer, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			else { return nil }
			return Confirmation(
				id: token, movieID: movieID, movie: target.reviewTitle, release: title,
				indexer: "\(source) (#\(row.indexerId))", overriding: needsOverride)
		}

		func searchAgain() async {
			guard browser?.review === self, generation == session.generation else { return }
			await browser?.searchAgain()
		}

		func submit(_ selection: Confirmation) async {
			guard !Task.isCancelled, confirmation == selection else { return }
			let grabs = session.grabs
			let claim = ReleaseGrabs.Attempt(selection)
			grabs.attempts[row.id] = claim
			token = UUID()
			problem = nil
			do {
				try await session.withMutation { [row] in try await $0.grab(row, movieID: selection.movieID) }
				claim.state = .accepted
			} catch is RadarrWriteError {
				claim.state = .uncertain
			} catch {
				guard generation == session.generation else { return }
				// Filling an unmatched movie can mutate the cached object before a 409.
				// Discard all pre-correction snapshots before releasing the claim.
				let failure = error as? RadarrError
				if failure == .http(404) || row.mappedMovieId != selection.movieID { grabs.epoch = UUID() }
				grabs.attempts[row.id] = nil
				if error is CancellationError { return }
				declined = true
				switch failure {
				case .http(404): break  // The expired state offers a new search.
				case .http(405): problem = .connection(.unsupported)
				case .http(409): problem = .grabRejected
				default: problem = .connection(ConnectionForm.Model.Problem(error))
				}
				return
			}
			guard generation == session.generation else { return }
			session.historyChanges.revision = UUID()
			await checkActivity()
		}

		func checkActivity() async {
			guard let attempt, attempt.state != .sending, !attempt.checking, !Task.isCancelled else { return }
			attempt.checking = true
			defer { attempt.checking = false }
			let movieID = attempt.selection.movieID
			let queue = session.historyChanges.queue ?? MovieQueue.Model(session: session)
			let history = MovieHistory.Model(session: session, movieID: movieID)
			async let refresh: Void = queue.load()
			await history.load()
			await refresh
			guard generation == session.generation, !Task.isCancelled else { return }
			// Even an exact historic grab may predate this request. Never promote a lost reply to accepted.
			attempt.historyMatch = history.stale ? nil : history.items?.contains {
				$0.eventType == "grabbed" && $0.movieId == movieID && $0.data?.releaseID == row.id
			}
			attempt.queueMatch = queue.failedPage != nil || queue.loading ? nil : queue.items?.contains {
				$0.isTransferEvidence && $0.matchedID == movieID && $0.title == row.title && $0.indexer == row.indexer
			}
		}
	}
}

extension MovieSummary {
	var reviewTitle: String {
		let year = releaseYear.map { " (\($0))" } ?? ""
		return "\(displayTitle)\(year) · #\(id)"
	}
}
