import MagnesiumModule
import SonarrAPI
import SwiftUI

enum SonarrTab: String, Codable, CaseIterable {
	case series, calendar, queue, wanted, history
	var icon: String {
		switch self {
		case .series: "tv"
		case .calendar: "calendar"
		case .queue: "arrow.down.circle"
		case .wanted: "tray.full"
		case .history: "clock"
		}
	}
}

struct TabLayout: Codable {
	var order = SonarrTab.allCases
	var hidden = Set<SonarrTab>()
	static func key(_ id: UUID) -> String { "Sonarr.tabs.\(id)" }
	var visible: [SonarrTab] { order.filter { !hidden.contains($0) } }
	mutating func toggle(_ tab: SonarrTab) {
		if hidden.contains(tab) { hidden.remove(tab) } else if visible.count > 1 { hidden.insert(tab) }
	}
	static func read(_ data: Data) -> Self {
		guard var layout = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
		var seen = Set<SonarrTab>()
		layout.order = (layout.order + SonarrTab.allCases).filter { seen.insert($0).inserted }
		return layout.visible.isEmpty ? Self() : layout
	}
}

struct TabEditor: View {
	@AppStorage private var data: Data
	init(id: UUID) { _data = AppStorage(wrappedValue: Data(), TabLayout.key(id)) }
	var body: some View {
		let layout = TabLayout.read(data)
		List {
			Section {
				ForEach(layout.order, id: \.self) { tab in
					Button {
						var updated = layout
						updated.toggle(tab)
						save(updated)
					} label: {
						HStack {
							Label(tab.rawValue.capitalized, systemImage: tab.icon)
							Spacer()
							Image(systemName: layout.hidden.contains(tab) ? "circle" : "checkmark.circle.fill")
						}
					}.accessibilityValue(layout.hidden.contains(tab) ? "Hidden" : "Visible")
						.disabled(layout.visible == [tab])
				}
				.onMove { offsets, index in
					var updated = layout
					updated.order.move(fromOffsets: offsets, toOffset: index)
					save(updated)
				}
			} footer: {
				Text("Tap to show or hide a tab. Drag to reorder. The first visible tab opens by default.")
			}
			Button("Reset Tabs") { save(TabLayout()) }
		}
		#if os(iOS)
			.environment(\.editMode, .constant(.active))
		#endif
		.navigationTitle("Tabs")
	}
	private func save(_ layout: TabLayout) { data = (try? JSONEncoder().encode(layout)) ?? Data() }
}

struct SonarrTabs: View {
	private struct BadgeRequest: Equatable { let active: Bool; let revision, activity: UUID }
	let library: Library
	let schedule: Schedule
	let name: String
	let menu: AnyView
	@AppStorage private var data: Data
	@Environment(\.scenePhase) private var phase
	@State private var active = 0
	@State private var selected: SonarrTab
	init(library: Library, schedule: Schedule, name: String, menu: AnyView) {
		self.library = library; self.schedule = schedule; self.name = name; self.menu = menu
		let key = TabLayout.key(library.installation)
		_data = AppStorage(wrappedValue: Data(), key)
		_selected = State(
			initialValue: TabLayout.read(UserDefaults.standard.data(forKey: key) ?? Data()).visible.first ?? .series)
	}
	var body: some View {
		let visible = TabLayout.read(data).visible
		TabView(selection: $selected) {
			ForEach(visible, id: \.self) { tab in
				Tab(tab.rawValue.capitalized, systemImage: tab.icon, value: tab) {
					ModuleStack(menu: menu) {
						switch tab {
						case .series: LibraryView(model: library).navigationTitle(name)
						case .calendar: ScheduleView(model: schedule, library: library).navigationTitle("Calendar")
						case .history: HistoryView(library: library)
						case .wanted: WantedView(library: library).navigationTitle("Wanted")
						case .queue: QueueView(library: library).navigationTitle("Queue")
						}
					}
				}
				#if !os(tvOS)
					.badge(tab == .queue ? active : 0)
				#endif
			}
		}
		.sheet(item: Bindable(library).releaseScope) { scope in ReleasesView(library: library, scope: scope) }
		.safeAreaInset(edge: .bottom) { JobBanner(jobs: library.jobs) }
		.task(id: phase) { if phase == .active { await library.jobs.watch() } }
		.task(id: phase == .active ? ObjectIdentifier(library) : nil) { if phase == .active { await library.watchLive() } }
		.onChange(of: name, initial: true) { _, value in library.serverName = value }
		.onChange(of: visible) { _, tabs in if !tabs.contains(selected) { selected = tabs.first ?? .series } }
		.task(
			id: BadgeRequest(
				active: phase == .active && visible.contains(.queue), revision: library.jobs.revision,
				activity: library.activityRevision)
		) {
			guard phase == .active, visible.contains(.queue) else { return }
			var filter = QueueFilter()
			filter.status = "downloading"
			while !Task.isCancelled {
				if let page = try? await library.client.queue(filter, page: 1, limit: 1) { active = page.totalRecords }
				try? await Task.sleep(for: .seconds(30))
			}
		}
	}
}
