import MagnesiumModule
import SonarrAPI
import SwiftUI

struct EpisodeDetails: View {
	let episode: Episode
	let type: String?
	let model: Details
	let client: Client
	let seriesID: Int
	let library: Library
	var activitySeries: Series?
	private var monitored: Bool { model.episodes?.first { $0.id == episode.id }?.monitored ?? episode.monitored }
	private func toggle() {
		Task { await library.apply(.episodes([episode.id], !monitored), to: seriesID, details: model) }
	}
	@State private var retry = UUID()
	@Environment(\.scenePhase) private var phase

	var body: some View {
		List {
			if let show = activitySeries {
				ActivityHeader(
					id: seriesID, library: library, title: show.title,
					facts: [episode.numbering(type: type), episode.title, episode.airDate], overview: episode.overview)
				Section {
					EpisodeSearchButton(jobs: library.jobs, id: episode.id).buttonStyle(.borderedProminent).controlSize(.large)
					NavigationLink {
						SeriesDetails(show: show, library: library)
					} label: {
						Label("View Series", systemImage: "tv").frame(minHeight: 44)
					}
				}
			}
			Section(episode.numbering(type: type)) {
				if activitySeries == nil, let url = episode.images?.first?.address { Still(url: url) }
				if let date = episode.airtime {
					Text(date.formatted(date: .long, time: .shortened))
				} else if let date = episode.airDate {
					Text(date)
				}
				EpisodeStatus(episode: episode)
				InteractiveButton(library: library, scope: .episode(seriesID, episode.id))
				if activitySeries == nil { EpisodeSearchButton(jobs: library.jobs, id: episode.id) }
				let busy = library.isMonitoring(seriesID, .episodes([episode.id], !monitored))
				Button(action: toggle) {
					Label(monitored ? "Monitored" : "Unmonitored", systemImage: monitored ? "bookmark.fill" : "bookmark")
				}.disabled(busy).actionProgress(busy, "Updating monitoring")
					.monitorSwipe(monitored, enabled: !busy, action: toggle)
				if activitySeries == nil, let overview = episode.overview, !overview.isEmpty { Text(overview) }
			}
			NavigationLink("Episode History") { HistoryView(library: library, scope: .episode(episode.id)) }
			Section("Episode file") {
				if let file = model.files?.file(for: episode) {
					fileInfo(file)
				} else if !episode.hasFile {
					Text("No file imported")
				} else if let issue = model.fileProblem {
					ProblemView(problem: issue) { retry = UUID() }
				} else if model.files == nil {
					LoadingRows("Loading file", count: 1)
				} else {
					Text("Referenced file not found")
				}
			}
		}
		.navigationTitle(activitySeries == nil ? (episode.title ?? "Episode") : "Episode")
		#if os(iOS)
			.navigationBarTitleDisplayMode(.inline)
			.contentMargins(.top, activitySeries == nil ? nil : 0, for: .scrollContent)
			.ignoresSafeArea(.container, edges: activitySeries == nil ? [] : .top)
		#endif
		.task(id: phase == .active ? retry : nil) {
			if phase == .active, episode.hasFile, model.files == nil { await model.loadFiles(seriesID, client: client) }
		}
	}

	@ViewBuilder private func fileInfo(_ file: EpisodeFile) -> some View {
		let shared = (model.episodes ?? []).filter { $0.episodeFileId == file.id && $0.id != episode.id }
		if !shared.isEmpty {
			LabeledContent("Shared with", value: shared.map { $0.numbering(type: type) }.joined(separator: ", "))
		}
		if let path = file.relativePath { Text(path).font(.footnote.monospaced()).selectableText() }
		LabeledContent("Size", value: file.size, format: .byteCount(style: .file))
		if let quality = file.quality?.quality?.name { LabeledContent("Quality", value: quality) }
		if let below = file.qualityCutoffNotMet { Text(below ? "Below cutoff" : "Cutoff met") }
		SonarrDisclosure("Release Details") {
			if let revision = file.quality?.revision {
				Text("Revision \(revision.version ?? 1) · Real \(revision.real ?? 0)")
			}
			if let languages = file.languages {
				LabeledContent("Languages", value: languages.compactMap(\.name).joined(separator: ", "))
			}
			if let group = file.releaseGroup { LabeledContent("Release group", value: group) }
			if let formats = file.customFormats, !formats.isEmpty {
				LabeledContent("Formats", value: formats.compactMap(\.name).joined(separator: ", "))
			}
			if let score = file.customFormatScore { Text("Format score: \(score)") }
		}
		if let streams = file.mediaInfo {
			SonarrDisclosure("Media Streams") {
				LabeledContent(
					"Video", value: [streams.resolution, streams.videoCodec].compactMap { $0 }.joined(separator: " "))
				LabeledContent(
					"Audio",
					value: [streams.audioCodec, streams.audioChannels?.formatted(), streams.audioLanguages]
						.compactMap { $0 }.joined(separator: " "))
				if let count = streams.audioStreamCount { Text("\(count) audio streams") }
				if let subtitles = streams.subtitles { LabeledContent("Subtitles", value: subtitles) }
			}
		}
	}
}
