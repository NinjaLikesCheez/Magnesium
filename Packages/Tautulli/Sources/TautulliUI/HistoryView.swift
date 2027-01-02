import CommonUI
import SwiftUI
import TautulliAPI

struct HistoryView: View {
	let client: TautulliClient
	let name: String
	let stream: LiveStream?
	@State private var model: Model
	@State private var showingFilters = false

	init(client: TautulliClient, name: String, stream: LiveStream? = nil) {
		self.client = client
		self.name = name
		self.stream = stream
		_model = State(initialValue: Model(query: HistoryQuery(ratingKey: stream?.ratingKey)))
	}

	var body: some View {
		List {
			Section {
				if let stream {
					Text(stream.title).font(.headline)
					Text("Choose a recorded play to compare. A matching item does not identify a specific session.")
				} else {
					Button("History Filters", systemImage: "line.3.horizontal.decrease") { showingFilters = true }
				}
			} header: {
				Text(name)
			} footer: {
				Text("Playback times: \(TimeZone.current.identifier)")
			}
			if model.rows.isEmpty && !model.loading && model.problem == nil {
				ContentUnavailableView("No recorded plays", systemImage: "clock")
			}
			ForEach(model.rows) { play in
				NavigationLink {
					PlayDetail(client: client, play: play, stream: stream)
				} label: {
					VStack(alignment: .leading, spacing: 5) {
						Text(play.title).font(.headline)
						Text("\(play.viewer) · \(play.player)")
						if let date = play.date { Text(date.formatted(date: .abbreviated, time: .shortened)) }
						Text(play.details.decision ?? "Decision unknown").foregroundStyle(.secondary)
						if let percent = play.percent { Text("\(percent)% complete") }
						if play.archived { Text("Archived").font(.caption) }
						if play.groupCount > 1 { Text("\(play.groupCount) grouped sessions") }
					}.font(.subheadline)
				}
			}
			if model.loading {
				ProgressView("Loading history")
			} else if model.hasMore && model.problem == nil {
				Button("Load More") { model.next() }
			}
		}
		.navigationTitle(stream == nil ? "History" : "Previous Plays")
		.searchable(text: $model.query.search, prompt: "Search on server")
		.sheet(isPresented: $showingFilters) { HistoryFilters(client: client, query: $model.query) }
		.task(id: model.requestID) { [request = model.requestID] in
			await model.load(request) { try await client.history($0, start: $1) }
		}
		.panel(item: $model.problem) { problem in
			ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { model.next() }
		}
		.privacySensitive()
	}
}

extension HistoryView {
	@MainActor @Observable
	final class Model {
		var query: HistoryQuery {
			didSet {
				guard query != oldValue else { return }
				rows = []
				offset = 0
				hasMore = true
				next()
			}
		}
		var problem: Problem?
		private(set) var rows: [Play] = []
		private(set) var loading = true
		private(set) var requestID = UUID()
		private(set) var hasMore = true
		private(set) var offset = 0

		init(query: HistoryQuery) { self.query = query }

		func next() {
			problem = nil
			loading = true
			requestID = UUID()
		}

		func load(_ token: UUID, fetch: @MainActor (HistoryQuery, Int) async throws -> HistoryPage) async {
			guard token == requestID, loading else { return }
			do {
				if offset == 0 && !query.search.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
				guard token == requestID, !Task.isCancelled else { return }
				let page = try await fetch(query, offset)
				guard token == requestID, !Task.isCancelled else { return }
				var seen = Set(rows.map(\.id))
				let fresh = page.rows.filter { seen.insert($0.id).inserted }
				rows += fresh
				offset += page.rows.count
				if fresh.isEmpty {
					hasMore = !page.rows.isEmpty && (page.count.map { offset < $0 } ?? false)
				} else {
					hasMore = page.count.map { rows.count < $0 } ?? (page.rows.count == 25)
				}
			} catch {
				guard token == requestID, !Task.isCancelled else { return }
				problem = Problem(error)
			}
			loading = false
		}
	}
}
