import Common
import Foundation
import Observation
import RadarrAPI

extension ReleasePush {
	enum Problem: VisualError {
		case rejected, conflict, unsupported, invalid
		case connection(ConnectionForm.Model.Problem)

		var title: String { "External release" }
		var systemName: String { "exclamationmark.triangle" }
		var subtitle: String {
			switch self {
			case .rejected: "Radarr rejected this release under its automatic rules. Check the release before trying again."
			case .conflict: "This release may already exist. Check Queue and History before trying again."
			case .unsupported: "This server doesn’t support external releases."
			case .invalid: "Radarr couldn’t validate these details. Check the title and release information."
			case .connection(let issue): issue.subtitle
			}
		}

		init(_ error: any Error) {
			switch error as? RadarrError {
			case .http(404), .http(405): self = .unsupported
			case .http(409): self = .conflict
			case .validation: self = .invalid
			default: self = .connection(ConnectionForm.Model.Problem(error))
			}
		}
	}

	struct Confirmation: Equatable, Identifiable {
		let id: UUID
		let movieID: Int
		let movie, title, quality: String
		let kind: ExternalRelease.Kind
		let published: Date
	}

	@MainActor @Observable final class Attempt {
		enum State { case sending, approved, delayed, uncertain }
		let selection: Confirmation
		var state = State.sending
		var checking = false
		var queueMatch: Bool?
		var historyMatch: Bool?

		init(_ selection: Confirmation) { self.selection = selection }
	}

	@MainActor @Observable final class Model {
		private let session: RadarrSession
		private let generation: UUID
		let movie: MovieSummary
		var title = "" {
			didSet {
				guard !title.utf8.elementsEqual(oldValue.utf8) else { return }
				link = ""
				invalidatePreview()
			}
		}
		var link = "" { didSet { changed() } }
		var kind = ExternalRelease.Kind.torrent { didSet { changed() } }
		var published: Date { didSet { changed() } }
		private var token = UUID()
		private var request: UUID?
		private var submitted: ExternalRelease.Identity?
		private(set) var preview: ReleasePreview?
		var problem: Problem?
		var loading: Bool { request != nil }
		var current: Bool { generation == session.generation && session.isConfigured }
		var canParse: Bool { current && !loading && ExternalRelease.validTitle(title) && attempt == nil }
		var release: ExternalRelease? { ExternalRelease(title: title, link: link, kind: kind, published: published) }
		var attempt: Attempt? {
			guard current, let key = submitted ?? release?.identity else { return nil }
			return session.grabs.pushes[key]
		}

		init(session: RadarrSession, movie: MovieSummary, published: Date = .now) {
			self.session = session
			generation = session.generation
			self.movie = movie
			self.published = published
		}

		private func changed() {
			token = UUID()
			problem = nil
		}

		private func invalidatePreview() {
			changed()
			request = nil
			preview = nil
		}

		func parse() async {
			guard canParse, !Task.isCancelled else { return }
			invalidatePreview()
			let id = UUID()
			request = id
			defer { if request == id { request = nil } }
			do {
				let result = try await session.withClient { [title] in try await $0.parseRelease(title) }
				guard current, request == id, !Task.isCancelled else { return }
				preview = result
			} catch {
				guard current, request == id, !Task.isCancelled else { return }
				problem = Problem(error)
			}
		}

		var blocker: String? {
			guard let preview else { return nil }
			guard preview.parsed else { return "Radarr couldn’t parse the title. Include the movie name, year and quality." }
			guard let match = preview.movie, match.id > 0, Int32(exactly: match.id) != nil else {
				return "No clear library match. Add the year or check the title."
			}
			guard match.id == movie.id else { return "Different movie. Radarr chooses the match; you can’t override it here." }
			guard preview.quality != nil else { return "Unknown quality. Include the source and resolution in the title." }
			return nil
		}

		var confirmation: Confirmation? {
			guard current, !loading, attempt == nil, release != nil, blocker == nil,
				let quality = preview?.quality, let match = preview?.movie else { return nil }
			return Confirmation(id: token, movieID: match.id, movie: match.reviewTitle, title: title,
				quality: quality, kind: kind, published: published)
		}

		func submit(_ selection: Confirmation) async {
			guard !Task.isCancelled, confirmation == selection, let release,
				let approved = preview?.movie else { return }
			let grabs = session.grabs
			let claim = Attempt(selection)
			grabs.pushes[release.identity] = claim
			submitted = release.identity
			invalidatePreview()
			let revision = token
			let activity = session.activityRevision
			do {
				// The push body cannot pin a movie. Recheck the approved mapping without sending the link.
				let fresh = try await session.withClient { try await $0.parseRelease(selection.title) }
				guard current, token == revision, !Task.isCancelled else { throw CancellationError() }
				guard fresh.parsed, let match = fresh.movie, match.id == selection.movieID,
					match.tmdbId == approved.tmdbId, match.reviewTitle == selection.movie,
					fresh.quality == selection.quality else { throw RadarrError.validation }
				let decision = try await session.withMutation(activity: activity, isCurrent: {
					self.current && self.token == revision && self.attempt === claim
				}) {
					try await $0.push(release, expectedMovieID: selection.movieID)
				}
				switch decision {
				case .approved: claim.state = .approved
				case .delayed: claim.state = .delayed
				case .rejected:
					grabs.pushes[release.identity] = nil
					submitted = nil
					problem = .rejected
					return
				}
			} catch is RadarrWriteError {
				claim.state = .uncertain
			} catch {
				grabs.pushes[release.identity] = nil
				submitted = nil
				guard current, !(error is CancellationError) else { return }
				problem = Problem(error)
				return
			}
			guard current else { return }
			link = ""
			session.historyChanges.invalidateActivity()
			await checkActivity()
		}

		func checkActivity() async {
			guard let attempt, attempt.state != .sending, !attempt.checking, !Task.isCancelled else { return }
			attempt.checking = true
			attempt.queueMatch = nil
			attempt.historyMatch = nil
			defer { attempt.checking = false }
			let selection = attempt.selection
			let queue = session.historyChanges.queue ?? MovieQueue.Model(session: session)
			let history = MovieHistory.Model(session: session, movieID: selection.movieID)
			async let refresh = queue.refreshActivity()
			await history.load()
			let receipt = await refresh
			guard current, !Task.isCancelled else { return }
			// PUSH- plus downloadUrl isn't unique for magnets. Similar activity never proves acceptance.
			attempt.historyMatch = history.stale ? nil : history.items?.contains {
				$0.eventType == "grabbed" && $0.movieId == selection.movieID && $0.sourceTitle == selection.title
			}
			attempt.queueMatch = queue.activityItems(for: receipt)?.contains {
				!$0.pendingRelease && $0.matchedID == selection.movieID && $0.title == selection.title
			}
		}
	}
}
