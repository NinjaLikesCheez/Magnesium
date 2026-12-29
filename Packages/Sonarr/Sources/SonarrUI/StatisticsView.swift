import SonarrAPI
import SwiftUI

struct StatisticsView: View {
	let client: Client
	let initial: LibraryStats
	@State private var filter = StatsFilter()
	@State private var stats: LibraryStats?
	@State private var folders: [RootFolder] = []
	@State private var profiles: [Named] = []
	@State private var tags: [Named] = []
	@State private var failure = false
	var body: some View {
		List {
			if let stats {
				Section("Series") {
					count("Total", stats.seriesCount)
					count("Monitored", stats.monitoredSeriesCount)
					count("Completed", stats.completedSeriesCount)
					count("Continuing", stats.continuingSeriesCount)
					count("Ended", stats.endedSeriesCount)
					count("Upcoming", stats.upcomingSeriesCount)
					count("Deleted", stats.deletedSeriesCount)
					count("Standard", stats.standardSeriesCount)
					count("Daily", stats.dailySeriesCount)
					count("Anime", stats.animeSeriesCount)
				}
				Section("Seasons") {
					count("Complete", stats.completedSeasonCount)
					count("Total", stats.seasonCount)
					if let fraction = stats.completion {
						ProgressView(value: fraction).accessibilityLabel("Season completion").accessibilityValue(
							fraction.formatted(.percent))
					}
				}
				Section("Episodes") {
					count("Total", stats.totalEpisodeCount)
					count("Monitored", stats.monitoredEpisodeCount)
					count("Aired", stats.aired)
					count("Unaired", stats.unairedEpisodeCount)
					count("Downloaded", stats.downloadedEpisodeCount)
					count("Missing", stats.missingEpisodeCount)
					count("Physical files", stats.episodeFileCount)
					LabeledContent("Storage", value: stats.sizeOnDisk, format: .byteCount(style: .file))
				}
				breakdown("Quality", stats.qualityStatistics)
				breakdown("Profiles", stats.qualityProfileStatistics)
				breakdown("Tags", stats.tagStatistics)
				Text("A series can have several tags. Their counts overlap. Aired is total minus Sonarr’s unaired count.")
			} else if failure {
				Button("Retry Statistics") { Task { await load() } }
			} else {
				ProgressView()
			}
		}
		.navigationTitle("Library Statistics")
		.toolbar {
			ActivityFilters(value: $filter, baseline: StatsFilter()) { draft in
				Picker("Monitoring", selection: draft.monitored) {
					Text("Any").tag(Bool?.none)
					Text("Monitored").tag(Optional(true))
					Text("Unmonitored").tag(Optional(false))
				}
				Picker("Type", selection: draft.seriesType) {
					Text("Any").tag(String?.none)
					ForEach(["standard", "daily", "anime"], id: \.self) { Text($0.capitalized).tag(Optional($0)) }
				}
				Toggle("Exclude type", isOn: draft.excludeType)
				Picker("Folder", selection: draft.folder) {
					Text("Any").tag(String?.none)
					ForEach(folders) { Text($0.path).tag(Optional($0.path)) }
				}
				Toggle("Exclude folder", isOn: draft.excludeFolder)
				named("Tag", tags, draft.tag)
				Toggle("Exclude tag", isOn: draft.excludeTag)
				named("Profile", profiles, draft.profile)
				Toggle("Exclude profile", isOn: draft.excludeProfile)
			}
		}
		.task {
			folders = (try? await client.roots()) ?? []
			tags = (try? await client.tags()) ?? []
			profiles = (try? await client.profiles()) ?? []
		}
		.task(id: filter) {
			if filter == StatsFilter() && stats == nil && !failure { stats = initial } else { await load() }
		}
		.refreshable { await load() }
	}
	private func load() async {
		let requested = filter
		stats = nil
		failure = false
		let result = try? await client.statistics(requested)
		guard !Task.isCancelled, filter == requested else { return }
		stats = result
		failure = result == nil
	}
	private func named(_ name: String, _ items: [Named], _ selected: Binding<Int?>) -> some View {
		Picker(name, selection: selected) {
			Text("Any").tag(Int?.none)
			ForEach(items.compactMap(\.id), id: \.self) { id in
				let item = items.first { $0.id == id }
				Text(item?.name ?? item?.label ?? "#\(id)").tag(Optional(id))
			}
		}
	}
	@ViewBuilder private func count(_ title: String, _ value: Int?) -> some View {
		if let value { LabeledContent(title, value: value.formatted()) }
	}
	private func breakdown(_ title: String, _ rows: [LibraryStats.Breakdown]) -> some View {
		Section(title) {
			ForEach(rows.indices, id: \.self) { index in
				let row = rows[index]
				VStack(alignment: .leading) {
					Text(row.title).font(.headline)
					count("Series", row.seriesCount)
					count("Files", row.episodeFileCount)
					LabeledContent("Storage", value: row.sizeOnDisk, format: .byteCount(style: .file))
				}.accessibilityElement(children: .combine)
			}
		}
	}
}
