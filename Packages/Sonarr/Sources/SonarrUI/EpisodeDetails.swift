import CommonUI
import SonarrAPI
import SwiftUI

struct EpisodeHeaderInfo {
	let title: String
	let facts: [String]
	let still: URL?

	init(episode: Episode, series: String?, type: String?) {
		let name = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let number = episode.numbering(type: type)
		title = name.isEmpty ? number : name
		facts = [series, title == number ? nil : number].compactMap { $0 }.filter { !$0.isEmpty }
		still = episode.images?.lazy.compactMap(\.address).first(where: PublicArtworkCache.accepts)
	}
}

struct EpisodeDetails: View {
	let episode: Episode
	let type: String?
	let model: Details
	let client: Client
	let seriesID: Int
	let library: Library
	var activitySeries: Series?
	var seriesTitle: String?
	private var monitored: Bool { model.episodes?.first { $0.id == episode.id }?.monitored ?? episode.monitored }
	private func toggle() {
		Task { await library.apply(.episodes([episode.id], !monitored), to: seriesID, details: model) }
	}
	@State private var retry = UUID()
	@Environment(\.scenePhase) private var phase

	var body: some View {
		let info = EpisodeHeaderInfo(episode: episode, series: activitySeries?.title ?? seriesTitle, type: type)
		return ArtworkDetailList(title: info.title, fallback: "Episode") { artwork in
			SeriesArtworkHero(
				id: seriesID, library: library, title: info.title, facts: info.facts,
				overview: episode.overview, still: info.still, artwork: artwork)
		} content: {
			Section {
				ViewThatFits(in: .horizontal) {
					HStack { availability }
					VStack(alignment: .leading, spacing: 6) { availability }
				}.padding(.vertical, 4).accessibilityElement(children: .combine)
				let busy = library.isMonitoring(seriesID, .episodes([episode.id], !monitored))
				Button(action: toggle) {
					Label(monitored ? "Monitored" : "Unmonitored", systemImage: monitored ? "bookmark.fill" : "bookmark")
				}.disabled(busy).actionProgress(busy, "Updating monitoring")
					.monitorSwipe(monitored, enabled: !busy, action: toggle)
			}
			Section {
				EpisodeSearchButton(jobs: library.jobs, id: episode.id)
				InteractiveButton(library: library, scope: .episode(seriesID, episode.id))
			}
			Section {
				NavigationLink {
					HistoryView(library: library, scope: .episode(episode.id))
				} label: {
					Label("Episode History", systemImage: "clock.arrow.circlepath")
				}
				if let show = activitySeries {
					NavigationLink {
						SeriesDetails(show: show, library: library)
					} label: {
						Label("View Series", systemImage: "tv")
					}
				}
			}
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
		.task(id: phase == .active ? retry : nil) {
			if phase == .active, episode.hasFile, model.files == nil { await model.loadFiles(seriesID, client: client) }
		}
	}

	@ViewBuilder private var availability: some View {
		EpisodeStatus(episode: episode).fontWeight(.semibold)
		if let date = episode.airtime {
			Text(date.formatted(date: .abbreviated, time: .shortened))
				.font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
		} else if let date = episode.airDate, type != "daily" {
			Text(date).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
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
