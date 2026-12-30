import MagnesiumModule
import SonarrAPI
import SwiftUI
import SwiftUINavigation

@Observable @MainActor final class Details {
	var loadRevision = UUID()
	var updatingMonitoring = false
	var metadata: Series?
	var episodes: [Episode]?
	var files: FileIndex?
	var tags: [Named] = []
	var profiles: [Named] = []
	var episodeProblem: Problem?
	var fileProblem: Problem?
	var metadataProblem: Problem?

	func loadEpisodes(_ id: Int, client: Client) async {
		guard !updatingMonitoring else { return }
		let revision = loadRevision
		do {
			let rows = try await client.episodes(id)
			try Task.checkCancellation()
			guard !updatingMonitoring, revision == loadRevision else { return }
			episodes = rows.sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
			episodeProblem = nil
		} catch {
			if revision == loadRevision, !Task.isCancelled, !(error is CancellationError) { episodeProblem = Problem(error) }
		}
	}
	func loadFiles(_ id: Int, client: Client) async {
		let revision = loadRevision
		do {
			let index = try await client.files(id)
			try Task.checkCancellation()
			guard revision == loadRevision else { return }
			files = index
			fileProblem = nil
		} catch {
			if revision == loadRevision, !Task.isCancelled, !(error is CancellationError) { fileProblem = Problem(error) }
		}
	}
	func loadMetadata(_ id: Int, client: Client) async {
		guard !updatingMonitoring else { return }
		let revision = loadRevision
		async let labels = try? client.tags()
		async let names = try? client.profiles()
		do {
			let fresh = try await client.details(id)
			try Task.checkCancellation()
			guard !updatingMonitoring, revision == loadRevision else { return }
			metadata = fresh
			metadataProblem = nil
		} catch {
			if revision == loadRevision, !Task.isCancelled, !(error is CancellationError) { metadataProblem = Problem(error) }
		}
		let lookups = await (labels, names)
		guard revision == loadRevision, !Task.isCancelled else { return }
		tags = lookups.0 ?? []
		profiles = lookups.1 ?? []
	}
}

struct SeriesDetails: View {
	let show: Series
	let library: Library
	private var client: Client { library.client }
	@State private var search: SearchTarget?
	@State private var navigation = Model()
	@State private var artwork = SeriesArtwork()

	@Observable @MainActor final class Model {
		@CasePathable enum Destination: Hashable, Identifiable {
			case season(SeasonScope)
			case information
			var id: Self { self }
		}
		var destination: Destination?
	}

	@Environment(\.scenePhase) private var phase
	@State private var model = Details()
	@State private var retry = UUID()
	private var current: Series { model.metadata ?? show }
	var body: some View {
		let groups = SeasonGroup.groups(show: current, episodes: model.episodes ?? [])
		return List {
			Section {
				SeriesHeader(
					show: current, library: library, toggle: { update(.series(!current.monitored)) },
					information: { navigation.destination = .information }, artwork: artwork
				)
				.monitorSwipe(current.monitored, enabled: !library.isMonitoring(show.id, .series(!current.monitored))) {
					update(.series(!current.monitored))
				}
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
			if !groups.isEmpty {
				Section {
					Button {
						navigation.destination = .season(.all)
					} label: {
						HStack {
							SeasonRow(show: current, library: library, group: nil, episodes: model.episodes)
							Image(systemName: "chevron.forward").font(.body.weight(.semibold))
								.foregroundStyle(.secondary).accessibilityHidden(true)
						}.padding(.vertical, 6).contentShape(Rectangle())
					}.buttonStyle(.plain)
				}
				ForEach(groups) { group in
					Section { season(group) }
				}
			} else if model.episodes != nil {
				Text("No episodes yet")
			} else if model.episodeProblem == nil {
				LoadingRows("Loading episodes")
			}
		}
		#if os(iOS)
			.navigationTitle(artwork.collapsed ? current.title : "")
			.toolbarBackground(.hidden, for: .navigationBar)
			.scrollEdgeEffectHidden(true, for: .top)
			.navigationBarTitleDisplayMode(.inline)
			.listStyle(.insetGrouped)
			.listSectionSpacing(10)
			.contentMargins(.top, 0, for: .scrollContent)
			.scrollContentBackground(.hidden)
			.frame(maxHeight: .infinity)
			.background(alignment: .top) { SeriesBackdrop(artwork: artwork) }
			.background(Color(uiColor: .systemGroupedBackground))
			.overlay(alignment: .top) { SeriesBarFade(artwork: artwork) }
			.coordinateSpace(name: SeriesArtwork.space)
			.ignoresSafeArea(.container, edges: .top)
			.onGeometryChange(for: CGFloat.self) {
				$0.safeAreaInsets.top
			} action: {
				artwork.barHeight = $0
			}
		#else
			.navigationTitle("Series Details")
		#endif
		#if os(macOS)
			.sheet(item: $artwork.selection) { SeriesArtworkViewer(selection: $0).frame(minWidth: 480, minHeight: 540) }
		#else
			.fullScreenCover(item: $artwork.selection) { SeriesArtworkViewer(selection: $0) }
		#endif
		.confirmSearch($search, library: library)
		.navigationDestination(item: $navigation.destination) { destination in
			switch destination {
			case .season(let scope):
				SeasonDetails(show: show, scope: scope, library: library, details: model)
			case .information:
				information
			}
		}
		.toolbar {
			MonitoringMenu(show: current, library: library, apply: update)
			NavigationLink {
				SeriesEditor(library: library, show: current)
			} label: {
				Label("Edit Series", systemImage: "pencil")
			}
			Menu("More", systemImage: "ellipsis") {
				Menu("Automatic Search", systemImage: "magnifyingglass") {
					Button("Entire Series") { search = SeasonScope.all.search(current) }
					ForEach(groups) { group in
						Button(group.scope.title) { search = group.scope.search(current) }
					}
				}
				NavigationLink {
					HistoryView(library: library, scope: .series(show.id, nil))
				} label: {
					Label("Series History", systemImage: "clock.arrow.circlepath")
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
					RemoveShows(library: library, shows: [current])
				} label: {
					Label("Remove Series", systemImage: "trash")
				}
			}
		}
		.onChange(of: library.monitoringRevision) { retry = UUID() }
		.refreshable { await reload() }
		.task(id: phase == .active ? retry : nil) {
			guard phase == .active else { return }
			await reload()
		}
	}

	private func reload() async {
		model.loadRevision = UUID()
		async let metadata: Void = model.loadMetadata(show.id, client: client)
		async let episodes: Void = model.loadEpisodes(show.id, client: client)
		async let files: Void = model.loadFiles(show.id, client: client)
		_ = await (metadata, episodes, files)
	}

	private var information: some View {
		List {
			Section("About") { summary }
			if let files = model.files {
				Section("Storage") {
					LabeledContent("Files", value: String(files.files.count))
					LabeledContent("Storage", value: files.totalBytes, format: .byteCount(style: .file))
				}
			}
		}.navigationTitle(current.title)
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

	private func season(_ group: SeasonGroup) -> some View {
		let busy = library.isMonitoring(show.id, .season(group.id, !group.monitored))
		let toggle = { update(.season(group.id, !group.monitored)) }
		return HStack(spacing: 0) {
			Button {
				navigation.destination = .season(group.scope)
			} label: {
				SeasonRow(show: current, library: library, group: group, episodes: model.episodes)
			}.buttonStyle(.plain)
			if group.season != nil {
				Bookmark(busy: busy, monitored: group.monitored, subject: group.scope.title, mixed: group.mixed, action: toggle)
					.tint(group.monitored ? Color.primary : .secondary)
			}
		}
		.listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 6))
		.monitorSwipe(group.monitored, enabled: group.season != nil && !busy, action: toggle)
		.contextMenu {
			InteractiveButton(library: library, scope: .season(show.id, group.id))
			Button("Automatic Search", systemImage: "magnifyingglass") { search = group.scope.search(current) }
		}
	}

	private func update(_ change: MonitorChange) {
		Task { await library.apply(change, to: show.id, details: model) }
	}
}

struct Still: View {
	let url: URL
	var body: some View {
		PublicArtwork(url: url, maxPixels: 1080) { image in
			image.resizable().scaledToFit()
		} placeholder: {
			Image(systemName: "photo")
		}
		.frame(maxHeight: 200).accessibilityHidden(true)
	}
}
