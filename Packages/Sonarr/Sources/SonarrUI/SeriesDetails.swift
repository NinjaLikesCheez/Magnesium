import SonarrAPI
import SwiftUI

@Observable @MainActor final class Details {
	var loadRevision = UUID()
	var metadata: Series?
	var episodes: [Episode]?
	var files: FileIndex?
	var tags: [Named] = []
	var profiles: [Named] = []
	var episodeProblem: Problem?
	var fileProblem: Problem?
	var metadataProblem: Problem?

	func loadEpisodes(_ id: Int, client: Client) async {
		let revision = loadRevision
		do {
			let rows = try await client.episodes(id)
			try Task.checkCancellation()
			guard revision == loadRevision else { return }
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
		let revision = loadRevision
		async let labels = try? client.tags()
		async let names = try? client.profiles()
		do {
			let fresh = try await client.details(id)
			try Task.checkCancellation()
			guard revision == loadRevision else { return }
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
	@State private var search: SearchTarget?
	@State private var selecting = false
	@State private var selection: Set<Int> = []
	@State private var expansion = SeasonExpansion()
	@Environment(\.scenePhase) private var phase
	@State private var model = Details()
	@State private var retry = UUID()
	private var current: Series { model.metadata ?? show }
	var body: some View {
		let groups = Dictionary(grouping: model.episodes ?? [], by: \.seasonNumber)
		let metadata = Dictionary(
			(current.seasons ?? []).map { ($0.seasonNumber, $0) }, uniquingKeysWith: { first, _ in first })
		let numbers = Set(groups.keys).union(metadata.keys).sorted(by: >)
		return List {
			Section {
				SeriesHeader(show: current, library: library) { update(.series(!current.monitored)) }
					.monitorSwipe(current.monitored) { update(.series(!current.monitored)) }
					.listRowInsets(EdgeInsets())
					.listRowBackground(Color.clear)

					#if !os(tvOS)
						.listRowSeparator(.hidden)
					#endif

			}
			#if os(iOS)
				.listSectionMargins(.horizontal, 0)
			#endif
			if let issue = model.metadataProblem { ProblemView(problem: issue) { retry = UUID() } }
			if let issue = model.fileProblem { Section("Files") { ProblemView(problem: issue) { retry = UUID() } } }
			if let issue = model.episodeProblem { Section("Episodes") { ProblemView(problem: issue) { retry = UUID() } } }
			if !current.monitored {
				Text("Series monitoring is off. Episode choices are saved but won’t trigger downloads.").font(.subheadline)
			}
			if !numbers.isEmpty {
				Section {
					ForEach(numbers, id: \.self) { number in
						season(number, metadata: metadata[number], episodes: groups[number] ?? [])
					}
				} header: {
					HStack {
						Text("Seasons").font(.headline).foregroundStyle(.primary)
						Spacer()
						Button(expansion.allOpen(numbers) ? "Collapse All" : "Expand All") {
							expansion.toggleAll(numbers)
						}.frame(minHeight: 44)
					}.textCase(nil)
				}
			} else if model.episodes != nil {
				Text("No episodes yet")
			} else if model.episodeProblem == nil {
				ProgressView("Loading episodes")
			}
		}
		.navigationTitle("Series")
		#if os(iOS)
			.navigationBarTitleDisplayMode(.inline)
			.contentMargins(.top, 0, for: .scrollContent)
			.ignoresSafeArea(.container, edges: .top)
		#endif
		.confirmSearch($search, library: library)
		.safeAreaInset(edge: .bottom) { if selecting { bulkBar } }
		.toolbar {
			Button(selecting ? "Done" : "Select") {
				selecting.toggle()
				selection = []
				if selecting && expansion.open.isEmpty { expansion.toggleAll(numbers) }
			}
			Menu("Automatic Search", systemImage: "magnifyingglass") {
				Button("Entire Series") { search = SearchTarget(command: .series(show.id), label: current.title) }
				ForEach(numbers, id: \.self) { number in
					Button(number == 0 ? "Specials" : "Season \(number)") { searchSeason(number) }
				}
			}
			NavigationLink {
				ManageFiles(library: library, show: current)
			} label: {
				Label("Episode Files", systemImage: "film")
			}
			NavigationLink {
				OrganizeView(library: library, shows: [current])
			} label: {
				Label("Organize", systemImage: "folder")
			}
			NavigationLink {
				SeriesEditor(library: library, show: current)
			} label: {
				Label("Edit Series", systemImage: "pencil")
			}
			NavigationLink {
				RemoveShows(library: library, shows: [current])
			} label: {
				Label("Remove Series", systemImage: "trash")
			}
			MonitoringMenu(show: current, busy: library.monitorBusy, apply: update)
			NavigationLink {
				List {
					Section("About") { summary }
					Section("History") {
						NavigationLink("Series History") { HistoryView(library: library, scope: .series(show.id, nil)) }
						ForEach(numbers, id: \.self) { number in
							NavigationLink(number == 0 ? "Specials" : "Season \(number)") {
								HistoryView(library: library, scope: .series(show.id, number))
							}
						}
					}
					if let files = model.files {
						Section("Storage") {
							LabeledContent("Files", value: String(files.files.count))
							LabeledContent("Storage", value: files.totalBytes, format: .byteCount(style: .file))
						}
					}
				}.navigationTitle(current.title)
			} label: {
				Label("Series details", systemImage: "info.circle")
			}
		}
		.onChange(of: library.monitoringRevision) { retry = UUID() }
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

	private func searchSeason(_ number: Int) {
		let label = number == 0 ? "Specials" : "Season \(number)"
		search = SearchTarget(command: .series(show.id, season: number), label: current.title + " · " + label)
	}
	@ViewBuilder private func season(_ number: Int, metadata: Season?, episodes: [Episode]) -> some View {
		let open = expansion.open.contains(number)
		let monitored = metadata?.monitored ?? episodes.contains(where: { $0.monitored })
		let mixed = episodes.contains(where: { $0.monitored }) && episodes.contains(where: { !$0.monitored })
		let toggle = { update(.season(number, !monitored)) }
		HStack(spacing: 4) {
			if metadata != nil && !selecting {
				Bookmark(
					monitored: monitored, subject: number == 0 ? "Specials" : "Season \(number)", mixed: mixed, action: toggle
				)
				.disabled(library.monitorBusy)
			}
			Button {
				expansion.toggle(number)
			} label: {
				SeasonRow(number: number, season: metadata, episodes: episodes, expanded: open)
			}.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
		}.monitorSwipe(monitored, enabled: !selecting && metadata != nil, action: toggle)
			.contextMenu {
				if !selecting {
					InteractiveButton(library: library, scope: .season(show.id, number))
					Button("Automatic Search", systemImage: "magnifyingglass") { searchSeason(number) }
				}
			}
		if open {
			if model.episodes == nil {
				if model.episodeProblem == nil {
					ProgressView("Loading episodes")
				} else {
					Text("Episodes unavailable").foregroundStyle(.secondary)
				}
			} else if episodes.isEmpty {
				Text("No episodes in this season").foregroundStyle(.secondary)
			}
			ForEach(episodes) { episode in
				episodeRow(episode)
			}
		}
	}
	private func update(_ change: MonitorChange) {
		Task {
			if await library.apply(change, to: show.id, details: model) {
				selection.removeAll()
				selecting = false
			}
		}
	}
	private var bulkBar: some View {
		HStack {
			Text("\(selection.count) selected").font(.subheadline)
			Spacer()
			Button("Search", systemImage: "magnifyingglass") {
				search = SearchTarget(command: .episodes(selection), label: "\(selection.count) episodes of \(current.title)")
			}.labelStyle(.iconOnly)
			Button("Monitor") { update(.episodes(selection, true)) }
			Button("Unmonitor") { update(.episodes(selection, false)) }
		}.disabled(selection.isEmpty || library.monitorBusy).padding().background(.regularMaterial)
	}
	@ViewBuilder private func episodeRow(_ episode: Episode) -> some View {
		let row = EpisodeRow(
			episode: episode, type: current.seriesType, quality: model.files?.file(for: episode)?.quality?.quality?.name)
		if selecting {
			let checked = selection.contains(episode.id)
			Button {
				if checked { selection.remove(episode.id) } else { selection.insert(episode.id) }
			} label: {
				HStack {
					Image(systemName: checked ? "checkmark.circle.fill" : "circle")
					row
				}
			}.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : [])
		} else {
			let toggle = { update(.episodes([episode.id], !episode.monitored)) }
			HStack(spacing: 0) {
				Bookmark(monitored: episode.monitored, subject: episode.title ?? "episode", action: toggle)
					.disabled(library.monitorBusy)
				NavigationLink {
					EpisodeDetails(
						episode: episode, type: current.seriesType, model: model, client: client, seriesID: show.id,
						library: library)
				} label: {
					row
				}
			}.monitorSwipe(episode.monitored, action: toggle)
				.contextMenu {
					InteractiveButton(library: library, scope: .episode(show.id, episode.id))
					EpisodeSearchButton(jobs: library.jobs, id: episode.id)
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
