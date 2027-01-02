import MagnesiumModule
import SonarrAPI
import SwiftUI

struct EpisodeLookup {
	let tvdb: Int
	let season: Int
	let number: Int

	init?(_ reference: MediaReference) {
		guard case .episode(let tvdb, let season, let number) = reference,
			tvdb > 0, season >= 0, number > 0
		else { return nil }
		self.tvdb = tvdb
		self.season = season
		self.number = number
	}

	struct Match: Identifiable {
		let show: Series
		let episode: Episode
		let episodes: [Episode]
		var id: Int { episode.id }

		@MainActor func makeDetails() -> Details {
			let details = Details()
			details.episodes = episodes
			return details
		}
	}

	func matches(client: Client) async throws -> [Match] {
		let shows = try await client.series()
		var results: [Match] = []
		var ids = Set<Int>()
		for show in shows where show.tvdbId == tvdb {
			try Task.checkCancellation()
			guard show.id > 0 else { throw Failure.invalidResponse }
			let episodes = try await client.episodes(show.id)
			for episode in episodes where episode.seasonNumber == season && episode.episodeNumber == number {
				guard episode.id > 0, ids.insert(episode.id).inserted else { throw Failure.invalidResponse }
				results.append(Match(show: show, episode: episode, episodes: episodes))
			}
		}
		return results
	}
}

struct LinkedEpisode: View {
	let session: Session
	let name: String
	let lookup: EpisodeLookup
	@Environment(\.scenePhase) private var phase
	@AppStorage private var expected: String

	init(session: Session, name: String, lookup: EpisodeLookup) {
		self.session = session
		self.name = name
		self.lookup = lookup
		_expected = AppStorage(wrappedValue: "", RotateKey.key(session.vault.id))
	}

	var body: some View {
		Group {
			if !expected.isEmpty {
				Text("Refresh paused. Open Rotate Server API Key in settings to verify access.")
			} else if let library = session.library {
				EpisodeMatches(library: library, name: name, lookup: lookup)
					.onChange(of: name, initial: true) { _, value in library.serverName = value }
					.sheet(item: Bindable(library).releaseScope) { ReleasesView(library: library, scope: $0) }
					.safeAreaInset(edge: .bottom) { JobBanner(jobs: library.jobs) }
					.task(id: phase) { if phase == .active { await library.jobs.watch() } }
					.monitoringAlert(library)
			} else if let problem = session.problem {
				ProblemView(problem: problem, retry: session.restore)
			} else if session.restored {
				ContentUnavailableView("Configure \(name) in Settings", systemImage: "gearshape")
			} else {
				ProgressView("Opening \(name)").task { session.restore() }
			}
		}.id(session.revision)
	}
}

private struct EpisodeMatches: View {
	let library: Library
	let name: String
	let lookup: EpisodeLookup
	@State private var matches: [EpisodeLookup.Match]?
	@State private var problem: Problem?

	var body: some View {
		if let matches {
			if matches.isEmpty {
				ContentUnavailableView("Episode not found in \(name)", systemImage: "tv")
			} else if matches.count == 1, let match = matches.first {
				MatchedEpisodeDetail(match: match, library: library)
			} else {
				List(matches) { match in
					NavigationLink {
						MatchedEpisodeDetail(match: match, library: library)
					} label: {
						VStack(alignment: .leading) {
							Text(match.show.title)
							Text(match.episode.title ?? match.episode.numbering(type: match.show.seriesType))
							Text("Sonarr #\(match.episode.id)").foregroundStyle(.secondary)
						}
					}
				}.navigationTitle("Choose an episode in \(name)")
			}
		} else if let problem {
			ProblemView(problem: problem) { self.problem = nil }
		} else {
			ProgressView("Finding episode in \(name)").task {
				do {
					let rows = try await lookup.matches(client: library.client)
					guard !Task.isCancelled else { return }
					matches = rows
				} catch {
					if !Task.isCancelled { problem = Problem(error) }
				}
			}
		}
	}
}

private struct MatchedEpisodeDetail: View {
	let match: EpisodeLookup.Match
	let library: Library
	@State private var details: Details

	init(match: EpisodeLookup.Match, library: Library) {
		self.match = match
		self.library = library
		_details = State(initialValue: match.makeDetails())
	}

	var body: some View {
		EpisodeDetails(
			episode: match.episode, type: match.show.seriesType, model: details, client: library.client,
			seriesID: match.show.id, library: library, activitySeries: match.show)
	}
}
