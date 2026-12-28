import SonarrAPI
import SwiftUI

struct QueueView: View {
	let library: Library
	@State private var pages = ServerPages<QueueEntry>()
	@State private var summary: QueueSummary?
	@State private var filter = QueueFilter()
	@State private var qualities: [Int: String] = [:]
	@State private var languages: [Int: String] = [:]
	@State private var shows: [Int: String] = [:]
	@Environment(\.scenePhase) private var phase
	private struct Request: Equatable {
		let filter: QueueFilter; let active: Bool
		let revision: UUID
	}
	var body: some View {
		List {
			if let summary {
				Section {
					Text("\(pages.total) matching · \(summary.unknownCount) unmatched of \(summary.totalCount)")
						.font(.subheadline).foregroundStyle(.secondary)
					if summary.errors || summary.unknownErrors {
						Label("Download errors", systemImage: "exclamationmark.circle").foregroundStyle(.red)
					}
					if summary.warnings || summary.unknownWarnings {
						Label("Downloads need attention", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
					}
				}
			}
			ForEach(pages.rows) { row in
				DisclosureGroup {
					QueueInformation(row: row, library: library)
				} label: {
					QueueLine(row: row)
				}
			}
			if pages.loading {
				ProgressView()
			} else if let problem = pages.problem {
				ProblemView(problem: problem) { Task { await load(false) } }
			} else if pages.rows.isEmpty {
				ContentUnavailableView("No matching downloads", systemImage: "tray")
			} else if pages.next != nil {
				Button("Load More") { Task { await load(false) } }
			}
		}
		.toolbar { Menu("Filter and Sort", systemImage: "line.3.horizontal.decrease.circle") { filters } }
		.refreshable { await load(true) }
		.task(id: Request(filter: filter, active: phase == .active, revision: library.jobs.revision)) {
			guard phase == .active else { return }
			await load(true)
			while !Task.isCancelled {
				do { try await Task.sleep(for: .seconds(15)) } catch { break }
				guard !pages.loading else { continue }
				let snapshot = pages
				let count = snapshot.rows.count
				let query = filter
				let fresh = ServerPages<QueueEntry>()
				repeat {
					await fresh.load(reset: false) { try await library.client.queue(query, page: $0) }
				} while fresh.rows.count < count && fresh.next != nil && fresh.problem == nil && !Task.isCancelled
				guard !Task.isCancelled else { return }
				if fresh.problem == nil, pages === snapshot, !pages.loading, pages.rows.count == count {
					pages = fresh
					summary = try? await library.client.queueStatus()
				}
			}
		}
	}
	private func load(_ reset: Bool) async {
		let query = filter
		await pages.load(reset: reset) { try await library.client.queue(query, page: $0) }
		guard !Task.isCancelled else { return }
		for row in pages.rows {
			if let show = row.series { shows[show.id] = show.title }
			if let item = row.quality?.quality, let id = item.id { qualities[id] = item.name }
			for language in row.languages ?? [] { if let id = language.id { languages[id] = language.name } }
		}
		summary = try? await library.client.queueStatus()
	}
	@ViewBuilder private var filters: some View {
		Toggle("Include Unmatched", isOn: $filter.unknown)
		choices("Series", shows, $filter.seriesIds)
		choices("Quality", qualities, $filter.quality)
		choices("Language", languages, $filter.languages)
		Picker("Protocol", selection: $filter.source) {
			Text("Any").tag(""); Text("Torrent").tag("torrent"); Text("Usenet").tag("usenet")
		}
		Picker("Status", selection: $filter.status) {
			Text("Any").tag("")
			ForEach(
				[
					"queued", "downloading", "paused", "delay", "completed", "warning", "failed", "downloadClientUnavailable",
					"fallback", "unknown",
				], id: \.self
			) { Text($0.capitalized).tag($0) }
		}
		Picker("Sort", selection: $filter.sort) {
			ForEach(["progress", "size", "status", "title", "quality", "languages", "series.sortTitle"], id: \.self) {
				Text($0 == "series.sortTitle" ? "Series" : $0.capitalized).tag($0)
			}
		}
		Toggle("Ascending", isOn: $filter.ascending)
		Button("Reset Filters") { filter = QueueFilter() }
	}
	private func choices(_ title: String, _ options: [Int: String], _ value: Binding<Int?>) -> some View {
		Picker(title, selection: value) {
			Text("Any").tag(Int?.none)
			ForEach(options.keys.sorted(), id: \.self) { id in Text(options[id] ?? "").tag(Optional(id)) }
		}
	}
}

private struct QueueLine: View {
	let row: QueueEntry
	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(row.series?.title ?? row.title ?? "Unmatched").font(.headline).lineLimit(2)
			if let episode = row.episode {
				Text(episode.numbering(type: row.series?.seriesType) + " · " + (episode.title ?? "")).lineLimit(1)
			} else if row.seriesId == nil {
				Text("Unmatched").foregroundStyle(.secondary)
			}
			if let progress = row.progress { ProgressView(value: progress) }
			HStack {
				Text(row.state)
				if let progress = row.progress { Text(progress, format: .percent.precision(.fractionLength(0))) }
				Spacer()
				if let eta = row.timeleft { Text("ETA \(eta)") }
			}.font(.caption).monospacedDigit()
		}.font(.subheadline).padding(.vertical, 4)
	}
}

private struct QueueInformation: View {
	let row: QueueEntry
	let library: Library
	@State private var related: [QueueEntry] = []
	@State private var details = Details()
	var body: some View {
		Group {
			if let issue = row.errorMessage { Text(issue).foregroundStyle(.red) }
			ForEach(Array((row.statusMessages ?? []).enumerated()), id: \.offset) { _, notice in
				Text(([notice.title].compactMap { $0 } + (notice.messages ?? [])).joined(separator: "\n"))
			}
			if let series = row.series { NavigationLink("View Series") { SeriesDetails(show: series, library: library) } }
			if let id = row.seriesId {
				ForEach(related.isEmpty ? [row] : related) { item in
					if let episode = item.episode {
						NavigationLink(episode.numbering(type: row.series?.seriesType) + " " + (episode.title ?? "")) {
							EpisodeDetails(
								episode: episode, type: row.series?.seriesType, model: details, client: library.client, seriesID: id,
								library: library)
						}
					}
				}
			}
			fields
		}.font(.subheadline)
			.task(id: row.id) {
				guard let id = row.seriesId, let download = row.downloadId else { return }
				let items = try? await library.client.queueDetails(series: id, episode: nil)
				related = items?.filter { $0.downloadId == download && $0.episode != nil } ?? []
			}
	}
	@ViewBuilder private var fields: some View {
		LabeledContent("Release", value: row.title ?? "Unknown")
		if let size = row.size, let bytes = Int64(exactly: size.rounded()) {
			LabeledContent("Size", value: bytes, format: .byteCount(style: .file))
		}
		if let eta = row.estimatedCompletionTime { LabeledContent("Completion", value: eta) }
		if let quality = row.quality?.quality?.name { LabeledContent("Quality", value: quality) }
		if let names = row.languages { Text(names.compactMap(\.name).joined(separator: ", ")) }
		if let formats = row.customFormats, !formats.isEmpty { Text(formats.compactMap(\.name).joined(separator: ", ")) }
		if let score = row.customFormatScore { LabeledContent("Score", value: String(score)) }
		if let state = row.trackedDownloadState { LabeledContent("State", value: state) }
		if let client = row.downloadClient { LabeledContent("Client", value: client) }
		if let source = row.protocol { LabeledContent("Protocol", value: source) }
		if let indexer = row.indexer { LabeledContent("Indexer", value: indexer) }
		if let path = row.outputPath { LabeledContent("Path", value: path) }
	}
}
