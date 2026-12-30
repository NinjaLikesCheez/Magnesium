import CommonUI
import SonarrAPI
import SwiftUI

struct QueueView: View {
	let library: Library
	@State private var pages = ServerPages<QueueEntry>()
	@State private var selecting = false
	@State private var importing = false
	@State private var selected = Set<Int>()
	@State private var review: QueueReview?
	@State private var summary: QueueSummary?
	@State private var filter = QueueFilter()
	@State private var qualities: [Int: String] = [:]
	@State private var languages: [Int: String] = [:]
	@State private var shows: [Int: String] = [:]
	@Environment(\.scenePhase) private var phase
	private struct Request: Equatable {
		let filter: QueueFilter; let active: Bool
		let revision, activity: UUID
	}
	var body: some View {
		List {
			if let summary, summary.errors || (filter.unknown && summary.unknownErrors) {
				Label("Download errors", systemImage: "exclamationmark.circle").foregroundStyle(.red)
			} else if let summary, summary.warnings || (filter.unknown && summary.unknownWarnings) {
				Label("Downloads need attention", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
			}
			ForEach(pages.rows) { row in
				if selecting {
					Button {
						if !selected.insert(row.id).inserted { selected.remove(row.id) }
					} label: {
						HStack {
							Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
							line(row)
						}
					}.buttonStyle(.plain)
				} else {
					NavigationLink {
						QueueInformation(row: row, library: library)
					} label: {
						line(row)
					}

					#if !os(tvOS)
						.swipeActions(edge: .trailing, allowsFullSwipe: false) {
							Button("Remove", systemImage: "trash") { review = QueueReview(selected: [row], removing: true) }.tint(
								.red)
							if row.pending {
								Button("Grab Now", systemImage: "arrow.down.circle") {
									review = QueueReview(selected: [row], removing: false)
								}.tint(.blue)
							}
						}
					#endif

				}
			}
			if pages.loading {
				if pages.rows.isEmpty {
					LoadingRows("Loading queue", layout: .poster)
				} else {
					ProgressView().accessibilityLabel("Loading more")
				}
			} else if let problem = pages.problem {
				ProblemView(problem: problem) { Task { await load(false) } }
			} else if pages.rows.isEmpty {
				ContentUnavailableView("No matching downloads", systemImage: "tray")
			} else if pages.next != nil {
				Button("Load More") { Task { await load(false) } }
			}
		}
		.sheet(
			item: $review,
			onDismiss: {
				selected = []; selecting = false
			}, content: { action in QueueReviewSheet(library: library, review: action) }
		)
		.onChange(of: filter) { selected = [] }
		.safeAreaInset(edge: .bottom) { if selecting { bulk } }
		.toolbar {
			Button(selecting ? "Done" : "Select") {
				selected = []; selecting.toggle()
			}
			Menu("Import and Releases", systemImage: "tray.and.arrow.down") {
				NavigationLink {
					ExternalReleaseView(library: library)
				} label: {
					Label("External Release", systemImage: "link")
				}
				Button("Import Files", systemImage: "folder") { importing = true }
				InteractiveButton(library: library, scope: .rss)
			}
			ActivityFilters(value: $filter, baseline: QueueFilter()) { draft in filters(draft) }
		}
		.navigationDestination(isPresented: $importing) { ImportView(library: library) }
		.refreshable { await load(true) }
		.task(
			id: Request(
				filter: filter, active: phase == .active, revision: library.jobs.revision, activity: library.activityRevision)
		) {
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
	private func line(_ row: QueueEntry) -> some View {
		ActivityRow(id: row.artworkID, library: library, title: row.heading, subtitle: row.context) {
			QueueProgress(row: row)
		}
	}
	private var bulk: some View {
		let chosen = pages.rows.filter { selected.contains($0.id) }
		return HStack {
			Button("Grab Now") { review = QueueReview(selected: chosen, removing: false) }
				.disabled(!chosen.contains(where: { $0.pending }))
			Button("Remove", role: .destructive) { review = QueueReview(selected: chosen, removing: true) }
		}.buttonStyle(.borderedProminent).controlSize(.large).disabled(chosen.isEmpty || pages.loading).padding()
			.sonarrBar()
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
	@ViewBuilder private func filters(_ draft: Binding<QueueFilter>) -> some View {
		Section("Transfers") {
			Picker("Status", selection: draft.status) {
				Text("Any").tag("")
				ForEach(
					[
						"queued", "downloading", "paused", "delay", "completed", "warning", "failed", "downloadClientUnavailable",
						"fallback", "unknown",
					], id: \.self
				) { Text($0 == "downloadClientUnavailable" ? "Client unavailable" : $0.capitalized).tag($0) }
			}

			Picker("Protocol", selection: draft.source) {
				Text("Any").tag(""); Text("Torrent").tag("torrent"); Text("Usenet").tag("usenet")
			}
			.pickerStyle(.segmented)
		}
		Section("Downloads") {
			Toggle("Include Unmatched", isOn: draft.unknown)
			choices("Series", shows, draft.seriesIds)
			choices("Quality", qualities, draft.quality)
			choices("Language", languages, draft.languages)
		}
		Section("Order") {
			Picker("Sort by", selection: draft.sort) {
				ForEach(["progress", "size", "status", "title", "quality", "languages", "series.sortTitle"], id: \.self) {
					Text($0 == "series.sortTitle" ? "Series" : $0.capitalized).tag($0)
				}
			}
			SortDirection(ascending: draft.ascending)
		}
	}
	private func choices(_ title: String, _ options: [Int: String], _ value: Binding<Int?>) -> some View {
		Picker(title, selection: value) {
			Text("Any").tag(Int?.none)
			ForEach(options.keys.sorted { (options[$0] ?? "") < (options[$1] ?? "") }, id: \.self) { id in
				Text(options[id] ?? "").tag(Optional(id))
			}
		}
	}
}

private struct QueueProgress: View {
	let row: QueueEntry
	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			if let progress = row.progress { ProgressView(value: progress) }
			HStack {
				Text(row.state).fontWeight(.semibold)
				if let progress = row.progress { Text(progress, format: .percent.precision(.fractionLength(0))) }
				Spacer()
				if let eta = row.timeleft { Text("ETA \(eta)") }
			}.font(.caption).monospacedDigit()
		}.padding(.top, 4)
	}
}

private struct QueueInformation: View {
	let row: QueueEntry
	let library: Library
	@State private var related: [QueueEntry] = []
	@State private var episodeProblem: Problem?
	@State private var retry = UUID()
	private struct EpisodeRequest: Equatable {
		let series: Int?
		let download: String?
		let retry: UUID
	}
	@State private var details = Details()
	@State private var artwork = SeriesArtwork()
	var body: some View {
		List {
			Section {
				SeriesArtworkHero(
					id: row.artworkID, library: library, title: row.heading, facts: row.downloadFacts, artwork: artwork
				)
				.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
				#if !os(tvOS)
					.listRowSeparator(.hidden)
				#endif
			}
			#if os(iOS)
				.listSectionMargins(.horizontal, 0)
			#endif
			Section { DownloadStatus(row: row) }
			if row.needsAttention { attention }
			actions
			episodes
			if hasRelease {
				Section("Release") {
					if let title = row.title {
						Text(title).font(.subheadline).fixedSize(horizontal: false, vertical: true).selectableText()
					}
					releaseFields
				}
			}
			if hasSource {
				Section("Source") { sourceFields }
			}
		}
		.seriesArtworkList(artwork, title: row.heading, fallback: "Download")
		.task(id: EpisodeRequest(series: row.artworkID, download: row.downloadId, retry: retry)) {
			related = []
			episodeProblem = nil
			guard let id = row.artworkID, let download = row.downloadId, !download.isEmpty else { return }
			do {
				let items = try await library.client.queueDetails(series: id, episode: nil)
				guard !Task.isCancelled else { return }
				related = items.filter { $0.downloadId == download && $0.episode != nil }
			} catch {
				if !Task.isCancelled { episodeProblem = Problem(error) }
			}
		}
	}

	private var attention: some View {
		Section {
			VStack(alignment: .leading, spacing: 6) {
				Label("Needs attention", systemImage: "exclamationmark.triangle.fill")
					.font(.headline).foregroundStyle(.orange)
				ForEach(Array(row.downloadMessages.enumerated()), id: \.offset) { _, message in
					Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
				}
			}.padding(.vertical, 4)
			NavigationLink {
				RemotePaths(client: library.client, server: library.serverName)
			} label: {
				Label("Remote Path Mappings", systemImage: "folder")
			}
		}
	}

	private var actions: some View {
		Section {
			if let series = row.series {
				NavigationLink {
					SeriesDetails(show: series, library: library)
				} label: {
					Label("View Series", systemImage: "tv")
				}
			}
			if let download = row.downloadId, !download.isEmpty {
				NavigationLink {
					HistoryView(library: library, scope: .download(download))
				} label: {
					Label("Download History", systemImage: "clock.arrow.circlepath")
				}
				if !row.pending {
					NavigationLink {
						ImportView(library: library, download: row)
					} label: {
						Label("Import Files", systemImage: "tray.and.arrow.down")
					}
				}
			}
		}
	}

	@ViewBuilder private var episodes: some View {
		if let id = row.artworkID, row.episode != nil || !related.isEmpty || episodeProblem != nil {
			Section("Episodes") {
				if let episodeProblem { ProblemView(problem: episodeProblem) { retry = UUID() } }
				ForEach(related.isEmpty ? [row] : related) { item in
					if let episode = item.episode {
						NavigationLink {
							EpisodeDetails(
								episode: episode, type: row.series?.seriesType, model: details, client: library.client,
								seriesID: id, library: library, activitySeries: row.series)
						} label: {
							VStack(alignment: .leading, spacing: 3) {
								Text(episode.numbering(type: row.series?.seriesType))
									.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
								if let title = episode.title, !title.isEmpty { Text(title).font(.headline) }
							}.padding(.vertical, 3).accessibilityElement(children: .combine)
						}
					}
				}
			}
		}
	}

	private var hasRelease: Bool {
		row.title != nil || row.quality?.quality?.name != nil || row.languages?.isEmpty == false
			|| row.customFormats?.isEmpty == false || row.customFormatScore != nil
	}

	private var hasSource: Bool {
		[row.trackedDownloadState, row.downloadClient, row.protocol, row.indexer, row.outputPath]
			.contains(where: { $0?.isEmpty == false })
	}

	@ViewBuilder private var releaseFields: some View {
		if let quality = row.quality?.quality?.name { LabeledContent("Quality", value: quality) }
		if let names = row.languages, !names.isEmpty {
			LabeledContent("Languages", value: names.compactMap(\.name).joined(separator: ", "))
		}
		if let formats = row.customFormats, !formats.isEmpty {
			LabeledContent("Formats", value: formats.compactMap(\.name).joined(separator: ", "))
		}
		if let score = row.customFormatScore { LabeledContent("Score", value: String(score)) }
	}

	@ViewBuilder private var sourceFields: some View {
		if let state = row.trackedDownloadState { LabeledContent("State", value: state) }
		if let client = row.downloadClient { LabeledContent("Client", value: client) }
		if let source = row.protocol { LabeledContent("Protocol", value: source) }
		if let indexer = row.indexer { LabeledContent("Indexer", value: indexer) }
		if let path = row.outputPath, !path.isEmpty {
			VStack(alignment: .leading, spacing: 4) {
				Text("Path").font(.caption).foregroundStyle(.secondary)
				Text(path).font(.subheadline.monospaced()).fixedSize(horizontal: false, vertical: true).selectableText()
			}.accessibilityElement(children: .combine)
		}
	}
}

private struct DownloadStatus: View {
	let row: QueueEntry
	@Environment(\.dynamicTypeSize) private var size

	var body: some View {
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
			: AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
		VStack(alignment: .leading, spacing: 10) {
			layout {
				Text(row.state).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
				if let progress = row.progress {
					Text(progress, format: .percent.precision(.fractionLength(0)))
						.font(.title2.bold()).fixedSize()
				}
			}
			if let progress = row.progress {
				ProgressView(value: progress).tint(row.needsAttention ? .orange : .teal).accessibilityHidden(true)
			}
			layout {
				if let total = row.downloadSize {
					transfer(total).frame(maxWidth: .infinity, alignment: .leading)
				}
				if let time = row.timeleft, !time.isEmpty {
					Label("ETA \(time)", systemImage: "clock")
				}
			}.font(.subheadline).foregroundStyle(.secondary)
			completion.font(.subheadline).foregroundStyle(.secondary)
		}.monospacedDigit().padding(.vertical, 6).accessibilityElement(children: .combine)
	}

	private func transfer(_ total: Int64) -> Text {
		let amount = total.formatted(.byteCount(style: .file))
		if let bytes = row.downloadedBytes {
			return Text("\(bytes.formatted(.byteCount(style: .file))) of \(amount)")
		}
		return Text("\(amount) total")
	}

	@ViewBuilder private var completion: some View {
		if let eta = row.estimatedCompletionTime {
			let date =
				(try? Date(eta, strategy: .iso8601))
				?? (try? Date(eta, strategy: .iso8601.time(includingFractionalSeconds: true)))
			if let date { LabeledContent("Completion", value: date.formatted(date: .abbreviated, time: .shortened)) }
		}
	}
}
