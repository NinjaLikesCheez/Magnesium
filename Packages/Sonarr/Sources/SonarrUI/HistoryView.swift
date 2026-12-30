import MagnesiumModule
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

private struct HistoryDetail: View {
	let library: Library
	let event: HistoryEvent
	let linked: Bool
	@State private var confirm = false
	@State private var updating = false
	@State private var result: String?
	var body: some View {
		List {
			ActivityHeader(
				id: event.seriesId > 0 ? event.seriesId : nil, library: library, title: event.series?.title ?? event.label,
				facts: [event.label, event.timestamp, event.episode?.title])
			if let title = event.sourceTitle { Text(HistoryEvent.safe(title)).font(.headline) }
			if let quality = event.quality?.quality?.name { LabeledContent("Quality", value: quality) }
			if let score = event.customFormatScore { LabeledContent("Score", value: String(score)) }
			if let names = event.languages {
				LabeledContent("Languages", value: names.compactMap(\.name).joined(separator: ", "))
			}
			ForEach(event.fields.keys.sorted(), id: \.self) { key in LabeledContent(key, value: event.fields[key] ?? "") }
			if let id = event.downloadId, !id.isEmpty, !linked {
				NavigationLink("Related Events") { HistoryView(library: library, scope: .download(id)) }
			}
			if let result {
				Text(result)
			} else if event.eligible {
				Button("Mark as Failed", role: .destructive) { confirm = true }.disabled(updating)
			}
		}
		.navigationTitle(event.label)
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
