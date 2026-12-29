import SonarrAPI
import SwiftUI

@MainActor @Observable final class Blocklist {
	let pages = ServerPages<BlockedRelease>()
	var filter = BlockFilter()
	var selected = Set<Int>()
	var busy = false
	var message: String?
	var review: Action?
	enum Action: Identifiable {
		case remove(Set<Int>), clear
		var id: String {
			switch self {
			case .clear: "Clear Entire Blocklist"
			case .remove(let ids): "Unblock \(ids.count) Release\(ids.count == 1 ? "" : "s")"
			}
		}
		var explanation: String {
			switch self {
			case .clear: "This clears every blocked release on this server, including those hidden by filters."
			case .remove: "Only the selected releases will be eligible again."
			}
		}
	}
	func load(_ client: Client, reset: Bool) async {
		let current = filter
		if reset { selected.removeAll(); review = nil }
		await pages.load(reset: reset) { try await client.blocked(current, page: $0) }
	}
	func removeOne(_ id: Int, client: Client, jobs: Jobs) async {
		await apply(.remove([id]), client: client, jobs: jobs)
	}
	func confirm(_ client: Client, jobs: Jobs) async {
		guard let review else { return }
		await apply(review, client: client, jobs: jobs)
	}
	private func apply(_ review: Action, client: Client, jobs: Jobs) async {
		guard !busy, !jobs.busy(.clearBlocklist) else { return }
		self.review = nil
		busy = true
		message = nil
		defer { busy = false }
		switch review {
		case .clear:
			await jobs.submit(.clearBlocklist)
		case .remove(let ids):
			guard !ids.isEmpty, ids.isSubset(of: pages.rows.map(\.id)) else { return }
			do { try await client.unblock(ids) } catch {
				message = "Removal not confirmed. Check the refreshed list before trying again."
			}
		}
		await load(client, reset: true)
	}
}

struct BlocklistView: View {
	let library: Library
	@State private var model = Blocklist()
	@State private var selecting = false
	@State private var titles: [Int: String] = [:]
	private var busy: Bool { model.busy || library.jobs.busy(.clearBlocklist) }
	var body: some View {
		@Bindable var model = model
		List {
			if let message = model.message { Text(message).foregroundStyle(.secondary) }
			ForEach(model.pages.rows) { row in
				if selecting {
					Button {
						if !model.selected.insert(row.id).inserted { model.selected.remove(row.id) }
					} label: {
						HStack {
							Image(systemName: model.selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
							label(row)
						}
					}.accessibilityAddTraits(model.selected.contains(row.id) ? .isSelected : [])
				} else {
					NavigationLink {
						BlockedDetail(library: library, row: row, model: model)
					} label: {
						label(row)
					}
				}
			}
			if model.pages.loading {
				ProgressView()
			} else if let problem = model.pages.problem {
				ProblemView(problem: problem) { Task { await model.load(library.client, reset: false) } }
			} else if model.pages.rows.isEmpty {
				ContentUnavailableView("No blocked releases match", systemImage: "checkmark.circle")
			} else if model.pages.next != nil {
				Button("Load More") { Task { await model.load(library.client, reset: false) } }
			}
		}
		.navigationTitle("Blocklist")
		.toolbar {
			ActivityFilters(value: $model.filter, baseline: BlockFilter()) { draft in
				Picker("Series", selection: draft.series) {
					Text("All").tag(Int?.none)
					ForEach(titles.keys.sorted { (titles[$0] ?? "") < (titles[$1] ?? "") }, id: \.self) { id in
						Text(titles[id] ?? "#\(id)").tag(Optional(id))
					}
				}
				Picker("Protocol", selection: draft.transport) {
					Text("All").tag(String?.none)
					Text("Torrent").tag(Optional("torrent"))
					Text("Usenet").tag(Optional("usenet"))
				}
				Picker("Sort by", selection: draft.order) {
					Text("Date").tag(BlockFilter.Order.date)
					Text("Series").tag(BlockFilter.Order.series)
					Text("Release").tag(BlockFilter.Order.title)
					Text("Indexer").tag(BlockFilter.Order.indexer)
				}
				SortDirection(ascending: draft.ascending)
			}
			Button(selecting ? "Done" : "Select") {
				selecting.toggle(); model.selected.removeAll()
			}
			Menu("More", systemImage: "ellipsis.circle") {
				Button("Clear Entire Blocklist", role: .destructive) { model.review = .clear }
			}.disabled(busy)
		}
		.safeAreaInset(edge: .bottom) {
			if selecting {
				Button("Unblock Selected (\(model.selected.count))") { model.review = .remove(model.selected) }
					.buttonStyle(.borderedProminent).controlSize(.large).padding().disabled(model.selected.isEmpty || busy)
			}
		}
		.sheet(item: $model.review) { action in
			NavigationStack {
				List {
					Section(library.serverName) {
						Text(action.explanation)
						Text("Unblocking does not start a download.")
						if case .remove(let ids) = action {
							ForEach(model.pages.rows.filter { ids.contains($0.id) }) { row in Text(row.sourceTitle ?? "#\(row.id)") }
						}
					}
					Button(action.id, role: .destructive) {
						Task { await model.confirm(library.client, jobs: library.jobs) }
					}.disabled(busy).controlSize(.large).buttonStyle(.borderedProminent)
				}
				.navigationTitle("Review")
				.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.review = nil } } }
			}.presentationDetents([.medium, .large])
		}
		.task(id: model.filter) { await model.load(library.client, reset: true) }
		.task {
			let shows = library.shows ?? []
			let available: [Series]
			if shows.isEmpty { available = (try? await library.client.series()) ?? [] } else { available = shows }
			for show in available { titles[show.id] = show.title }
		}
		.onChange(of: library.jobs.busy(.clearBlocklist)) { _, clearing in
			if !clearing && !model.busy { Task { await model.load(library.client, reset: true) } }
		}
		.refreshable { await model.load(library.client, reset: true) }
	}
	private func label(_ row: BlockedRelease) -> some View {
		ActivityRow(
			id: row.seriesId, library: library, title: row.series?.title ?? "Series #\(row.seriesId)",
			subtitle: row.sourceTitle
		) {
			Text([row.indexer, row.date.map { String($0.prefix(10)) }].compactMap { $0 }.joined(separator: " · "))
		}
	}
}

private struct BlockedDetail: View {
	let library: Library
	let row: BlockedRelease
	let model: Blocklist
	@State private var episodes: [Episode] = []
	@State private var confirming = false
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		List {
			ActivityHeader(
				id: row.seriesId, library: library, title: row.series?.title ?? "Blocked release",
				facts: [row.indexer, row.protocol, row.quality?.quality?.name])
			Section("Release") {
				Text(row.sourceTitle ?? "#\(row.id)").selectableText()
				if let date = row.date { Text(date) }
				if let reason = row.message { Text(HistoryEvent.safe(reason)) }
			}
			if let ids = row.episodeIds, !ids.isEmpty {
				Section("Episodes") {
					ForEach(ids, id: \.self) { id in
						Text(episodes.first { $0.id == id }?.activityTitle(type: row.series?.seriesType) ?? "Episode #\(id)")
					}
				}
			}
			Button("Unblock Release") { confirming = true }
				.buttonStyle(.borderedProminent).controlSize(.large)
				.disabled(model.busy || library.jobs.busy(.clearBlocklist))
		}
		.confirmationDialog(
			"Unblock this release on \(library.serverName)?", isPresented: $confirming, titleVisibility: .visible
		) {
			Button("Unblock", role: .destructive) {
				Task {
					await model.removeOne(row.id, client: library.client, jobs: library.jobs)
					dismiss()
				}
			}
		} message: {
			Text("This release will be eligible again. Unblocking does not start a download.")
		}
		.task { episodes = (try? await library.client.episodes(row.seriesId)) ?? [] }
	}
}
