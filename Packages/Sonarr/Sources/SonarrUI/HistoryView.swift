import CommonUI
import SonarrAPI
import SwiftUI

struct HistoryView: View {
	let library: Library
	var scope: HistoryScope = .all
	@State private var pages = ServerPages<HistoryEvent>()
	@State private var filter = HistoryFilter()
	@State private var shows: [Int: String] = [:]
	@State private var qualities: [Int: String] = [:]
	@State private var languages: [Int: String] = [:]
	@State private var recent: [HistoryEvent] = []
	@Environment(\.scenePhase) private var phase
	private struct Request: Equatable {
		let scope: HistoryScope
		let filter: HistoryFilter
		let revision: UUID
		let active: Bool
	}
	private var events: [HistoryEvent] {
		var seen = Set<Int>()
		return (recent + pages.rows).filter { seen.insert($0.id).inserted }
	}
	var body: some View {
		let request = Request(scope: scope, filter: filter, revision: library.activityRevision, active: phase == .active)
		List {
			ForEach(events) { row in
				NavigationLink {
					HistoryDetail(
						library: library, event: row, linked: scope != .all && row.downloadId.map { scope == .download($0) } == true
					)
				} label: {
					ActivityRow(
						id: row.seriesId > 0 ? row.seriesId : nil, library: library, title: row.series?.title ?? row.label,
						subtitle: row.episode?.activityTitle(type: row.series?.seriesType)
					) {
						Text(row.label).fontWeight(.semibold)
						Text(row.timestamp).foregroundStyle(.secondary)
					}
				}
			}
			if pages.loading {
				if events.isEmpty {
					LoadingRows("Loading history", layout: .poster)
				} else {
					ProgressView().accessibilityLabel("Loading more")
				}
			} else if let problem = pages.problem {
				ProblemView(problem: problem) { Task { await load(false) } }
			} else if events.isEmpty {
				ContentUnavailableView("No events", systemImage: "clock")
			} else if pages.next != nil {
				Button("Load More") { Task { await load(false) } }
			}
		}
		.navigationTitle("History")
		.toolbar {
			if scope == .all {
				NavigationLink {
					BlocklistView(library: library)
				} label: {
					Label("Blocklist", systemImage: "nosign")
				}
				ActivityFilters(value: $filter, baseline: HistoryFilter()) { draft in
					Picker("Event", selection: draft.event) {
						Text("Any").tag(Int?.none)
						ForEach(Array(HistoryEvent.titles.indices), id: \.self) { index in
							Text(HistoryEvent.titles[index]).tag(Optional(index))
						}
					}
					choice("Series", shows, draft.series)
					choice("Quality", qualities, draft.quality)
					choice("Language", languages, draft.language)
					TextField("Download ID", text: draft.download).autocorrectionDisabled()
				}
			}
		}
		.refreshable { await load(true) }
		.task(id: request) {
			guard request.active else { return }
			await load(true)
			guard scope == .all, filter == HistoryFilter() else { return }
			while !Task.isCancelled {
				do { try await Task.sleep(for: .seconds(30)) } catch { break }
				guard let date = events.first?.date else { await load(true); continue }
				if let rows = try? await library.client.historySince(date), !Task.isCancelled {
					var seen = Set(events.map(\.id))
					recent = rows.filter { seen.insert($0.id).inserted }.sorted { $0.date > $1.date } + recent
				}
			}
		}
	}
	private func choice(_ name: String, _ items: [Int: String], _ binding: Binding<Int?>) -> some View {
		Picker(name, selection: binding) {
			Text("Any").tag(Int?.none)
			ForEach(items.keys.sorted(), id: \.self) { key in Text(items[key] ?? "").tag(Optional(key)) }
		}
	}
	private func load(_ reset: Bool) async {
		if reset { recent = [] }
		let query = filter
		await pages.load(reset: reset) { try await library.client.history(scope, filter: query, page: $0) }
		for event in pages.rows {
			if let show = event.series { shows[show.id] = show.title }
			if let quality = event.quality?.quality, let id = quality.id { qualities[id] = quality.name }
			for language in event.languages ?? [] { if let id = language.id { languages[id] = language.name } }
		}
	}
}

extension HistoryEvent {
	var timestamp: String {
		let value =
			(try? Date(date, strategy: .iso8601))
			?? (try? Date(date, strategy: .iso8601.time(includingFractionalSeconds: true)))
		return value?.formatted(date: .abbreviated, time: .shortened) ?? Self.safe(date)
	}
}

struct HistoryDetailInfo {
	struct Field: Identifiable {
		let id: String
		let label: String
		let value: String

		init?(_ key: String, _ text: String?) {
			guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
			id = key
			let words = key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
			label = words.prefix(1).uppercased() + words.dropFirst().lowercased()
			value = HistoryEvent.safe(text)
		}
	}

	let source: String?
	let release: [Field]
	let details: [Field]

	init(event: HistoryEvent) {
		source = Field("Source", event.sourceTitle)?.value
		release = [
			Field("Quality", event.quality?.quality?.name),
			Field("Languages", event.languages?.compactMap(\.name).joined(separator: ", ")),
			Field("Formats", event.customFormats?.compactMap(\.name).joined(separator: ", ")),
			Field("Format score", event.customFormatScore.map(String.init)),
		].compactMap { $0 }
		details = event.fields.sorted { $0.key < $1.key }.compactMap { Field($0.key, $0.value) }
	}
}

private struct HistoryDetail: View {
	let library: Library
	let event: HistoryEvent
	let linked: Bool
	@State private var confirm = false
	@State private var updating = false
	@State private var result: String?
	var body: some View {
		let info = HistoryDetailInfo(event: event)
		let episode = event.episode.map {
			EpisodeHeaderInfo(episode: $0, series: event.series?.title, type: event.series?.seriesType)
		}
		let name = episode?.title ?? event.series?.title
		let title = name ?? event.label
		return ArtworkDetailList(title: title, fallback: "History") { artwork in
			SeriesArtworkHero(
				id: event.seriesId > 0 ? event.seriesId : nil, library: library, title: title,
				facts: episode?.facts ?? (name == nil ? [event.timestamp] : []), still: episode?.still,
				artwork: artwork)
		} content: {
			Section {
				if name != nil {
					LabeledContent {
						Text(event.timestamp)
					} label: {
						Label(event.label, systemImage: event.eventType == "grabbed" ? "arrow.down.circle" : "clock")
					}
				}
				if let id = event.downloadId, !id.isEmpty, !linked {
					NavigationLink {
						HistoryView(library: library, scope: .download(id))
					} label: {
						Label("Related Events", systemImage: "clock.arrow.circlepath")
					}
				}
			}
			if info.source != nil || !info.release.isEmpty {
				Section("Release") {
					if let source = info.source {
						Text(source).font(.subheadline).fixedSize(horizontal: false, vertical: true).selectableText()
					}
					ForEach(info.release) { LabeledContent($0.label, value: $0.value) }
				}
			}
			if !info.details.isEmpty {
				Section("Event Details") {
					ForEach(info.details) { LabeledContent($0.label, value: $0.value) }
				}
			}
			if event.eligible {
				Section {
					if let result {
						Text(result)
					} else {
						Button("Mark as Failed", role: .destructive) { confirm = true }
							.disabled(updating).actionProgress(updating, "Marking as failed")
					}
				}
			}
		}
		.confirmationDialog("Mark this download as failed?", isPresented: $confirm, titleVisibility: .visible) {
			Button("Mark as Failed", role: .destructive) {
				guard !updating else { return }
				updating = true
				Task {
					do { try await library.client.markFailed(event); result = "Marked as failed." } catch {
						result = "Unable to confirm. Check History before trying again."
					}
					library.activityRevision = UUID()
					updating = false
				}
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("Sonarr may blocklist this release and search for a replacement on \(library.serverName).")
		}
	}
}
