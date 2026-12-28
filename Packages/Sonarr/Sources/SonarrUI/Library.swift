import Foundation
import SonarrAPI
import SwiftUI
import SwiftUINavigation

struct Choices: Codable, Equatable, Sendable {
	enum Order: String, CaseIterable, Codable { case title, added, airing, size, progress }
	enum Filter: String, CaseIterable, Codable { case all, monitored, unmonitored, continuing, ended, missing }
	var order = Order.title
	var filter = Filter.all
	var posters = false

	func visible(_ shows: [Series], search: String) -> [Series] {
		let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
		return shows.filter { show in
			guard matches(show) else { return false }
			return query.isEmpty || show.title.localizedStandardContains(query)
				|| show.alternateTitles?.contains(where: { $0.title.localizedStandardContains(query) }) == true
		}.sorted(by: before)
	}

	private func matches(_ show: Series) -> Bool {
		switch filter {
		case .all: true
		case .monitored: show.monitored
		case .unmonitored: !show.monitored
		case .continuing, .ended: show.status == filter.rawValue
		case .missing: (show.statistics?.missing ?? 0) > 0
		}
	}
	private func before(_ lhs: Series, _ rhs: Series) -> Bool {
		switch order {
		case .added where lhs.added != rhs.added: return (lhs.added ?? "") > (rhs.added ?? "")
		case .airing where lhs.nextAiring != rhs.nextAiring: return (lhs.nextAiring ?? "~") < (rhs.nextAiring ?? "~")
		case .size where lhs.statistics?.sizeOnDisk != rhs.statistics?.sizeOnDisk:
			return (lhs.statistics?.sizeOnDisk ?? -1) > (rhs.statistics?.sizeOnDisk ?? -1)
		case .progress where lhs.statistics?.fraction != rhs.statistics?.fraction:
			return (lhs.statistics?.fraction ?? -1) > (rhs.statistics?.fraction ?? -1)
		default:
			let result = lhs.title.localizedStandardCompare(rhs.title)
			return result == .orderedSame ? lhs.id < rhs.id : result == .orderedAscending
		}
	}
}

@Observable @MainActor final class Library {
	let client: Client
	let covers = Covers()
	private let key: String
	private let defaults: UserDefaults
	private var request: UUID?
	private(set) var revision = UUID()
	private(set) var shows: [Series]?
	var problem: Problem?
	var search = ""
	var selected: Int?
	var choices: Choices { didSet { defaults.set(try? JSONEncoder().encode(choices), forKey: key) } }
	static func preferenceKey(_ id: UUID) -> String { "Sonarr.library.\(id)" }
	init(id: UUID, client: Client, defaults: UserDefaults = .standard) {
		self.client = client
		self.defaults = defaults
		key = Self.preferenceKey(id)
		choices = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Choices.self, from: $0) } ?? Choices()
	}
	func stop() { request = nil }
	func refresh() async {
		let token = UUID()
		request = token
		do {
			let result = try await client.series()
			guard token == request, !Task.isCancelled else { return }
			shows = result
			revision = UUID()
			if let selected, !result.contains(where: { $0.id == selected }) { self.selected = nil }
			problem = nil
		} catch {
			guard token == request, !Task.isCancelled, !(error is CancellationError) else { return }
			problem = Problem(error)
		}
	}
}

struct LibraryView: View {
	@Environment(\.scenePhase) private var phase
	@Bindable var model: Library
	@State private var retry = UUID()
	@State private var results: [Series] = []
	@State private var filtered = false
	var body: some View {
		ScrollView {
			if let problem = model.problem {
				ProblemView(problem: problem) { retry = UUID() }
			}
			if let shows = model.shows {
				if shows.isEmpty {
					ContentUnavailableView("No series in this library", systemImage: "tv")
				} else if results.isEmpty && filtered {
					ContentUnavailableView.search(text: model.search)
				} else {
					let columns =
						model.choices.posters ? [GridItem(.adaptive(minimum: 145), alignment: .top)] : [GridItem(.flexible())]
					LazyVGrid(columns: columns, spacing: 16) {
						ForEach(results) { show in
							Button {
								model.selected = show.id
							} label: {
								SeriesRow(show: show, model: model)
							}.buttonStyle(.plain)
						}
					}.padding()
				}
			} else if model.problem == nil {
				ProgressView("Loading series")
			}
		}
		.searchable(text: $model.search, prompt: "Titles and aliases")
		.toolbar {
			Menu("Library options", systemImage: "line.3.horizontal.decrease") {
				Toggle("Posters", isOn: $model.choices.posters)
				Picker("Sort", selection: $model.choices.order) {
					ForEach(Choices.Order.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
				}
				Picker("Filter", selection: $model.choices.filter) {
					ForEach(Choices.Filter.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
				}
				Button("Refresh") { retry = UUID() }
			}
		}
		.refreshable { await model.refresh() }
		.task(id: phase == .active ? retry : nil) { if phase == .active { await model.refresh() } }
		.onDisappear { model.stop() }
		.task(id: FilterKey(search: model.search, choices: model.choices, revision: model.revision)) {
			guard let shows = model.shows else { return }
			let rows = await Self.filter(shows, model.search, model.choices)
			guard !Task.isCancelled else { return }
			results = rows
			filtered = true
		}
		.navigationDestination(item: $model.selected) { id in
			if let show = model.shows?.first(where: { $0.id == id }) { SeriesDetails(show: show, client: model.client) }
		}
	}
	private struct FilterKey: Equatable {
		let search: String
		let choices: Choices
		let revision: UUID
	}
	@concurrent private static func filter(_ shows: [Series], _ search: String, _ choices: Choices) async -> [Series] {
		choices.visible(shows, search: search)
	}
}

private struct SeriesRow: View {
	let show: Series
	let model: Library
	var body: some View {
		let layout = model.choices.posters ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
		layout {
			Poster(id: show.id, library: model).frame(width: model.choices.posters ? nil : 64)
			VStack(alignment: .leading) {
				Text(show.title).font(.headline)
				Text(
					[show.year.map(String.init), show.status, show.monitored ? "Monitored" : "Unmonitored"]
						.compactMap { $0 }.joined(separator: " · "))
				if let date = show.nextAiring { Text("Next: \(String(date.prefix(10)))") }
				if let stats = show.statistics {
					if let fraction = stats.fraction { ProgressView(value: fraction).accessibilityLabel("Progress") }
					Text("\(stats.missing) missing")
					if let size = stats.sizeOnDisk { Text(size, format: .byteCount(style: .file)) }
				}
			}.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
		}.contentShape(Rectangle()).accessibilityElement(children: .combine)
	}
}
