import Foundation
import MagnesiumModule
import SonarrAPI
import SwiftUI
import SwiftUINavigation

struct Choices: Codable, Equatable, Sendable {
	enum Order: String, CaseIterable, Codable { case title, added, airing, size, progress }
	enum Filter: String, CaseIterable, Codable { case all, monitored, unmonitored, continuing, ended, missing }
	var order = Order.title
	var filter = Filter.all
	var posters = true
	var custom: Int?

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
	let jobs: Jobs
	var activityRevision = UUID()
	var streamID = UUID()
	var releaseScope: ReleaseScope?
	var serverName = "Sonarr"
	private let key: String
	let installation: UUID
	private let defaults: UserDefaults
	private var request: UUID?
	private(set) var revision = UUID()
	private(set) var shows: [Series]?
	var problem: Problem?
	var saved: [SavedFilter] = []
	var filterTicket = UUID()
	var filtersFailed = false
	var activeFilter: SavedFilter? { saved.first { $0.id == choices.custom && $0.valid } }
	var search = ""
	var selected: Int?
	var monitoring: [Int: [PendingMonitor]] = [:]
	var monitorMessage: String?
	var monitoringRevision = UUID()
	var choices: Choices { didSet { defaults.set(try? JSONEncoder().encode(choices), forKey: key) } }
	static func preferenceKey(_ id: UUID) -> String { "Sonarr.library.\(id)" }
	init(id: UUID, client: Client, defaults: UserDefaults = .standard) {
		self.client = client
		installation = id
		jobs = Jobs(id: id, client: client, defaults: defaults)
		self.defaults = defaults
		key = Self.preferenceKey(id)
		choices = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Choices.self, from: $0) } ?? Choices()
	}
	func reconcile(_ show: Series) {
		request = nil
		var current = shows ?? []
		if let index = current.firstIndex(where: { $0.id == show.id }) {
			current[index] = show
		} else {
			current.append(show)
		}
		shows = current
		revision = UUID()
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
	@State private var lookup = false
	@State private var pending: Int?
	var body: some View {
		ScrollView {
			if let problem = model.problem {
				ProblemView(problem: problem) { retry = UUID() }.padding(.horizontal)
			}
			if let shows = model.shows, filtered || shows.isEmpty {
				if shows.isEmpty {
					ContentUnavailableView("No series in this library", systemImage: "tv")
				} else {
					controls
					if results.isEmpty && filtered {
						ContentUnavailableView {
							Label("No matching series", systemImage: "magnifyingglass")
						} description: {
							Text("Try a different title or filter.")
						} actions: {
							Button("Clear Search and Filters") {
								model.search = ""
								model.choices.filter = .all; model.choices.custom = nil
							}
						}
					} else {
						collection
					}
				}
			} else if model.problem == nil {
				if grid {
					LazyVGrid(columns: columns, spacing: 22) {
						ForEach(0..<8, id: \.self) { _ in
							VStack(alignment: .leading, spacing: 9) {
								RoundedRectangle(cornerRadius: 12).fill(.quaternary).aspectRatio(2.0 / 3, contentMode: .fit)
								Text(verbatim: "Series title").font(.headline)
								Text(verbatim: "Year and status").font(.subheadline)
							}.redacted(reason: .placeholder)
						}
					}.padding(.horizontal).padding(.top, 44)
						.accessibilityElement(children: .ignore).accessibilityLabel("Loading series")
				} else {
					LoadingRows("Loading series", layout: .poster, count: 5).padding(.horizontal).padding(.top, 44)
				}
			}
		}
		.searchable(text: $model.search, prompt: "Titles and aliases")
		.toolbar {
			NavigationLink {
				BatchView(library: model, matches: results)
			} label: {
				Label("Manage Series", systemImage: "checklist")
			}
			Button("Add Series", systemImage: "plus") { lookup = true }.disabled(model.shows == nil)
			Menu("Sort series", systemImage: "arrow.up.arrow.down") {
				Picker("Sort by", selection: $model.choices.order) {
					Text("Title").tag(Choices.Order.title)
					Text("Recently Added").tag(Choices.Order.added)
					Text("Next Airing").tag(Choices.Order.airing)
					Text("Largest First").tag(Choices.Order.size)
					Text("Progress").tag(Choices.Order.progress)
				}
				NavigationLink("Import Folders") { FolderImport(library: model) }
				Button("Refresh", systemImage: "arrow.clockwise") { retry = UUID() }
			}
		}
		.sheet(
			isPresented: $lookup, onDismiss: { if let pending { model.selected = pending; self.pending = nil } },
			content: {
				LookupSheet(library: model) { show in
					pending = show.id; lookup = false
				}
			}
		)
		.refreshable {
			await model.refresh(); await model.readFilters()
		}
		.task(id: phase) { if phase == .active { await model.readFilters() } }
		.task(id: phase == .active ? retry : nil) { if phase == .active { await model.refresh() } }
		.onDisappear { model.stop() }
		.task(
			id: FilterKey(
				active: phase == .active, custom: model.activeFilter, search: model.search, choices: model.choices,
				revision: model.revision)
		) {
			guard let shows = model.shows else { return }
			let rows = await Self.filter(shows, model.search, model.choices, model.activeFilter)
			guard !Task.isCancelled else { return }
			results = rows
			filtered = true
			guard phase == .active else { return }
			await model.covers.preload(rows.prefix(6).map(\.id), client: model.client)
		}
		.navigationDestination(item: $model.selected) { id in
			if let show = model.shows?.first(where: { $0.id == id }) { SeriesDetails(show: show, library: model) }
		}
	}
	@Environment(\.dynamicTypeSize) private var size
	private var grid: Bool { model.choices.posters && !size.isAccessibilitySize }
	private var controls: some View {
		let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
		return layout {
			Menu {
				ForEach(model.saved.filter { $0.valid }) { item in
					Button(item.label) {
						model.choices.filter = .all; model.choices.custom = item.id
					}
				}
				NavigationLink("Manage Saved Filters") { SavedFilters(library: model) }
				Picker(
					"Filter",
					selection: Binding(
						get: { model.choices.filter },
						set: {
							model.choices.custom = nil; model.choices.filter = $0
						})
				) {
					ForEach(Choices.Filter.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
				}
			} label: {
				HStack(spacing: 6) {
					Text(
						model.activeFilter?.label
							?? (model.choices.filter == .all ? "All Series" : model.choices.filter.rawValue.capitalized)
					)
					.font(.headline)
					Text(results.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
					Image(systemName: "chevron.down").font(.caption.bold())
				}.frame(minHeight: 44)
			}.tint(.primary).accessibilityHint("Filter series")
			if !size.isAccessibilitySize {
				Spacer()
				Picker("Layout", selection: $model.choices.posters) {
					Image(systemName: "square.grid.2x2").accessibilityLabel("Posters").tag(true)
					Image(systemName: "list.bullet").accessibilityLabel("List").tag(false)
				}.pickerStyle(.segmented).frame(width: 104)
			}
		}.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
	}

	private var columns: [GridItem] {
		grid
			? [GridItem(.adaptive(minimum: 145, maximum: 240), spacing: 16, alignment: .top)]
			: [GridItem(.flexible())]
	}

	private var collection: some View {
		LazyVGrid(columns: columns, spacing: grid ? 22 : 12) {
			ForEach(results) { show in
				SeriesTile(show: show, library: model, grid: grid)
			}
		}.padding(.horizontal).padding(.bottom)
	}

	private struct FilterKey: Equatable {
		let active: Bool
		let custom: SavedFilter?
		let search: String
		let choices: Choices
		let revision: UUID
	}
	@concurrent private static func filter(
		_ shows: [Series], _ search: String, _ choices: Choices, _ custom: SavedFilter?
	) async -> [Series] {
		let filtered = custom.map { filter in shows.filter { filter.matches($0) } } ?? shows
		return choices.visible(filtered, search: search)
	}
}
