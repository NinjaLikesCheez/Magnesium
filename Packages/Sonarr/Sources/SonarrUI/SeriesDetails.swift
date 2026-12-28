import SonarrAPI
import SwiftUI

@Observable @MainActor final class Details {
	var metadata: Series?
	var episodes: [Episode]?
	var files: FileIndex?
	var tags: [Named] = []
	var profiles: [Named] = []
	var episodeProblem: Problem?
	var fileProblem: Problem?
	var metadataProblem: Problem?

	func loadEpisodes(_ id: Int, client: Client) async {
		do {
			let rows = try await client.episodes(id)
			try Task.checkCancellation()
			episodes = rows.sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
			episodeProblem = nil
		} catch { if !Task.isCancelled, !(error is CancellationError) { episodeProblem = Problem(error) } }
	}
	func loadFiles(_ id: Int, client: Client) async {
		do {
			let index = try await client.files(id)
			try Task.checkCancellation()
			files = index
			fileProblem = nil
		} catch { if !Task.isCancelled, !(error is CancellationError) { fileProblem = Problem(error) } }
	}
	func loadMetadata(_ id: Int, client: Client) async {
		async let labels = try? client.tags()
		async let names = try? client.profiles()
		do {
			let fresh = try await client.details(id)
			try Task.checkCancellation()
			metadata = fresh
			metadataProblem = nil
		} catch { if !Task.isCancelled, !(error is CancellationError) { metadataProblem = Problem(error) } }
		let lookups = await (labels, names)
		guard !Task.isCancelled else { return }
		tags = lookups.0 ?? []
		profiles = lookups.1 ?? []
	}
}

struct SeriesDetails: View {
	let show: Series
	let library: Library
	private var client: Client { library.client }
	@State private var selectedSeason: Int?
	@Environment(\.scenePhase) private var phase
	@State private var model = Details()
	@State private var retry = UUID()
	private var current: Series { model.metadata ?? show }
	private var seasons: [Int] {
		let numbers = current.seasons?.map(\.seasonNumber) ?? []
		return Set(numbers + (model.episodes ?? []).map(\.seasonNumber)).sorted()
	}
	var body: some View {
		List {
			Section {
				SeriesHeader(show: current, library: library)
				if let overview = current.overview, !overview.isEmpty {
					Synopsis(text: overview)
				}
				DisclosureGroup("Series Details") {
					summary
					if let files = model.files {
						LabeledContent("Files", value: String(files.files.count))
						LabeledContent("Storage", value: files.totalBytes, format: .byteCount(style: .file))
					}
				}
			}
			if let issue = model.metadataProblem { ProblemView(problem: issue) { retry = UUID() } }
			if let issue = model.fileProblem { Section("Files") { ProblemView(problem: issue) { retry = UUID() } } }
			if let issue = model.episodeProblem { Section("Episodes") { ProblemView(problem: issue) { retry = UUID() } } }
			if let episodes = model.episodes {
				if episodes.isEmpty { Text("No episodes yet") }
				if let number = SeasonSelection.resolve(selectedSeason, available: seasons) {
					season(number, episodes: episodes)
				}
			} else if model.episodeProblem == nil {
				ProgressView("Loading episodes")
			}
		}
		.navigationTitle("Series")
		#if os(iOS)
			.navigationBarTitleDisplayMode(.inline)
		#endif
		.task(id: phase == .active ? retry : nil) {
			guard phase == .active else { return }
			async let metadata: Void = model.loadMetadata(show.id, client: client)
			async let episodes: Void = model.loadEpisodes(show.id, client: client)
			async let files: Void = model.loadFiles(show.id, client: client)
			_ = await (metadata, episodes, files)
		}
	}

	@ViewBuilder private var summary: some View {

		if let network = current.network { LabeledContent("Network", value: network) }
		if let runtime = current.runtime { Text("\(runtime) minutes") }
		if let certification = current.certification { LabeledContent("Certification", value: certification) }
		if let genres = current.genres, !genres.isEmpty { Text(genres.joined(separator: ", ")) }
		if let rating = current.ratings, let value = rating.value {
			Text("Rating: \(value.formatted()) · \(rating.votes ?? 0) votes")
		}
		if let titles = current.alternateTitles, !titles.isEmpty {
			LabeledContent("Also known as", value: titles.map(\.title).joined(separator: ", "))
		}
		if let tags = current.tags, !tags.isEmpty {
			let names = tags.map { id in model.tags.first { $0.id == id }?.label ?? "#\(id)" }
			LabeledContent("Tags", value: names.joined(separator: ", "))
		}
		if let profile = current.qualityProfileId {
			LabeledContent("Quality profile", value: model.profiles.first { $0.id == profile }?.name ?? "#\(profile)")
		}
		if let path = current.path { LabeledContent("Path", value: path) }
		if let id = current.tvdbId, let url = URL(string: "https://www.thetvdb.com/?tab=series&id=\(id)") {
			Link("TVDB", destination: url)
		}
		if let id = current.imdbId, id.hasPrefix("tt"), id.dropFirst(2).allSatisfy(\.isNumber) {
			if let url = URL(string: "https://imdb.com/title/\(id)/") { Link("IMDb", destination: url) }
		}
	}

	private func season(_ number: Int, episodes: [Episode]) -> some View {
		let season = current.seasons?.first { $0.seasonNumber == number }
		let rows = episodes.filter { $0.seasonNumber == number }
		return Section {
			Picker("Episodes", selection: Binding(get: { number }, set: { selectedSeason = $0 })) {
				ForEach(seasons, id: \.self) { item in
					Text(item == 0 ? "Specials" : "Season \(item)").tag(item)
				}
			}.pickerStyle(.menu)
			if rows.isEmpty { Text("No episodes in this season").foregroundStyle(.secondary) }
			if let url = season?.images?.first?.address { Still(url: url) }
			if let stats = season?.statistics { Text("\(stats.episodeFileCount) of \(stats.episodeCount) episodes") }
			ForEach(rows) { episode in
				NavigationLink {
					EpisodeDetails(episode: episode, type: current.seriesType, model: model, client: client, seriesID: show.id)
				} label: {
					VStack(alignment: .leading, spacing: 5) {
						Text(episode.numbering(type: current.seriesType)).font(.caption.monospacedDigit()).foregroundStyle(
							.secondary)
						Text(episode.title ?? "Untitled").font(.headline)
						EpisodeStatus(episode: episode)
					}.padding(.vertical, 4).accessibilityElement(children: .combine)
				}
			}
		}
	}
}

struct Still: View {
	let url: URL
	var body: some View {
		AsyncImage(url: url) { image in
			image.resizable().scaledToFit()
		} placeholder: {
			Image(systemName: "photo")
		}
		.frame(maxHeight: 200).accessibilityHidden(true)
	}
}
