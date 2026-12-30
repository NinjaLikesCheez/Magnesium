import MagnesiumModule
import SonarrAPI
import SwiftUI

@MainActor @Observable final class Wanted {
	var query = WantedQuery() { didSet { if oldValue != query { selection = []; pages = ServerPages() } } }
	var selection = Set<Int>()
	private var token = UUID()
	var pages = ServerPages<WantedEntry>()
	func load(_ client: Client, reset: Bool) async {
		let snapshot = query
		let original = pages
		let current = reset && !pages.rows.isEmpty ? ServerPages<WantedEntry>() : pages
		let count = pages.rows.count
		if reset { token = UUID() }
		let request = token
		await current.load(reset: reset) { try await client.wanted(snapshot, page: $0) }
		guard original === pages, token == request, !Task.isCancelled, reset else { return }
		while !current.loading, current.rows.count < count, current.next != nil, current.problem == nil, !Task.isCancelled {
			await current.load(reset: false) { try await client.wanted(snapshot, page: $0) }
		}
		guard original === pages, token == request, !Task.isCancelled else { return }
		if current.problem == nil {
			pages = current
			selection.formIntersection(current.rows.map(\.id))
		} else {
			original.problem = current.problem
		}
	}
}

struct WantedView: View {
	let library: Library
	@State private var search: SearchTarget?
	@State private var model = Wanted()
	@State private var selecting = false
	@Environment(\.scenePhase) private var phase
	private struct Request: Equatable {
		let query: WantedQuery
		let monitoring, jobs: UUID
		let active: Bool
	}
	var body: some View {
		let pages = model.pages
		let request = Request(
			query: model.query, monitoring: library.monitoringRevision, jobs: library.jobs.revision, active: phase == .active)
		List {
			Picker("Wanted", selection: $model.query.cutoff) {
				Text("Missing").tag(false)
				Text("Cutoff Unmet").tag(true)
			}.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
			Section {
				ForEach(pages.rows) { row in
					if selecting {
						Button {
							if !model.selection.insert(row.id).inserted { model.selection.remove(row.id) }
						} label: {
							HStack {
								Image(systemName: model.selection.contains(row.id) ? "checkmark.circle.fill" : "circle")
								WantedLabel(library: library, row: row)
							}
						}.disabled(pages.loading)
					} else {
						NavigationLink {
							WantedEpisode(row: row, library: library)
						} label: {
							WantedLabel(library: library, row: row)
						}
						.contextMenu { actions(row) }
					}
				}
				if pages.loading {
					if pages.rows.isEmpty {
						LoadingRows("Loading wanted episodes", layout: .poster)
					} else {
						ProgressView().accessibilityLabel("Loading more")
					}
				} else if let problem = pages.problem {
					ProblemView(problem: problem) { Task { await model.load(library.client, reset: pages.next == nil) } }
				} else if pages.rows.isEmpty {
					ContentUnavailableView("No matching episodes", systemImage: "checkmark.circle")
				} else if pages.next != nil {
					Button("Load More") { Task { await model.load(library.client, reset: false) } }
				}
			}
		}
		.confirmSearch($search, library: library)
		.safeAreaInset(edge: .bottom) {
			if selecting {
				let searching = library.jobs.busy(.episodes(model.selection))
				Button(model.selection.isEmpty ? "Select Episodes" : "Search Selected (\(model.selection.count))") {
					search = SearchTarget(
						command: .episodes(model.selection), label: "\(model.selection.count) selected episodes")
				}.buttonStyle(.borderedProminent).controlSize(.large).disabled(
					model.selection.isEmpty || pages.loading || searching
				)
				.actionProgress(searching, "Searching")
			}
		}
		.refreshable { await model.load(library.client, reset: true) }
		.task(id: request) {
			guard request.active else { return }
			await model.load(library.client, reset: true)
			while !Task.isCancelled {
				do { try await Task.sleep(for: .seconds(60)) } catch { break }
				if !model.pages.loading { await model.load(library.client, reset: true) }
			}
		}
		.toolbar {
			if !selecting {
				let searching = library.jobs.busy(
					.wanted(cutoff: model.query.cutoff, monitored: model.query.monitored, series: nil))
				Button("Search All Matching", systemImage: "magnifyingglass") {
					searchAll(nil)
				}.disabled(pages.total == 0 || pages.loading || searching).actionProgress(searching, "Searching")
			}
			Button(selecting ? "Done" : "Select") {
				selecting.toggle(); model.selection = []
			}
			ActivityFilters(value: $model.query, baseline: model.query.resetFilters) { draft in
				Section("Episodes") {
					Picker("Monitoring", selection: draft.monitored) {
						Text("Monitored").tag(true)
						Text("Unmonitored").tag(false)
					}.pickerStyle(.segmented)
				}
				Section("Order") {
					Picker("Sort by", selection: draft.sort) {
						Text("Air Date").tag("episodes.airDateUtc")
						Text("Last Search").tag("episodes.lastSearchTime")
						Text("Series").tag("series.sortTitle")
					}
					SortDirection(ascending: draft.ascending)
				}
			}
		}
	}
	private func searchAll(_ series: Series?) {
		let query = model.query
		let scope = query.monitored ? "monitored" : "unmonitored"
		let category = query.cutoff ? "episodes below cutoff" : "missing episodes"
		let target = series?.title ?? "all series (\(model.pages.total) episodes)"
		search = SearchTarget(
			command: .wanted(cutoff: query.cutoff, monitored: query.monitored, series: series?.id),
			label: "All \(scope) \(category) in \(target)")
	}
	@ViewBuilder private func actions(_ row: WantedEntry) -> some View {
		InteractiveButton(library: library, scope: .episode(row.seriesId, row.id))
		EpisodeSearchButton(jobs: library.jobs, id: row.id)
		if let series = row.series { Button("Search All Matching in Series") { searchAll(series) } }
		if let show = row.series { NavigationLink("View Series") { SeriesDetails(show: show, library: library) } }
		Button(row.episode.monitored ? "Unmonitor" : "Monitor") {
			Task { await library.apply(.episodes([row.id], !row.episode.monitored), to: row.seriesId) }
		}.disabled(library.isMonitoring(row.seriesId, .episodes([row.id], !row.episode.monitored)))
	}
}

extension WantedQuery {
	var resetFilters: Self {
		var defaults = Self()
		defaults.cutoff = cutoff
		return defaults
	}
}

private struct WantedLabel: View {
	let library: Library
	let row: WantedEntry
	var body: some View {
		ActivityRow(
			id: row.seriesId, library: library, title: row.series?.title ?? "Series \(row.seriesId)",
			subtitle: row.episode.activityTitle(type: row.series?.seriesType)
		) {
			VStack(alignment: .leading, spacing: 4) {
				HStack {
					Image(systemName: row.episode.monitored ? "bookmark.fill" : "bookmark")
						.accessibilityLabel(row.episode.monitored ? "Monitored" : "Unmonitored")
						.actionProgress(
							library.isMonitoring(row.seriesId, .episodes([row.id], !row.episode.monitored)), "Updating monitoring")
					if let date = row.episode.airtime {
						Text(date, style: .date)
					} else if let day = row.episode.airDate {
						Text(day)
					}
				}
				if let file = row.episodeFile {
					HStack {
						if let name = file.quality?.quality?.name { Text(name) }
						if let score = file.customFormatScore { Text("Score \(score)") }
					}
				}
			}.foregroundStyle(.secondary)
			if row.episodeFile?.qualityCutoffNotMet == true { Text("Below quality cutoff").foregroundStyle(.secondary) }
		}
	}
}

private struct WantedEpisode: View {
	let row: WantedEntry
	let library: Library
	@State private var details = Details()
	var body: some View {
		EpisodeDetails(
			episode: row.episode, type: row.series?.seriesType, model: details, client: library.client,
			seriesID: row.seriesId, library: library, activitySeries: row.series
		)
	}
}
