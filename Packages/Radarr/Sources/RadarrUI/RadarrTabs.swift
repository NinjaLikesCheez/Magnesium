import MagnesiumModule
import SwiftUI

// Add cases only when their destinations ship. Unknown saved IDs must not hide a working tab.
enum RadarrTab: String, CaseIterable {
	case movies

	var icon: String {
		switch self {
		case .movies: "film"
		}
	}
}

struct TabLayout: Codable {
	var order: [String]
	var hidden: Set<String>
	var visible: [String] { order.filter { !hidden.contains($0) } }

	@MainActor static func key(_ id: UUID) -> String {
		RadarrSession.preferenceKey("tabs", installationID: id)
	}

	static func read(_ data: Data, available: [String] = RadarrTab.allCases.map(\.rawValue)) -> Self {
		let initial = Self(order: available, hidden: [])
		guard var layout = try? JSONDecoder().decode(Self.self, from: data) else { return initial }
		var remaining = Set(available)
		layout.order = (layout.order + available).filter { remaining.remove($0) != nil }
		layout.hidden.formIntersection(available)
		return layout.visible.isEmpty ? initial : layout
	}

	mutating func toggle(_ id: String) {
		if hidden.remove(id) == nil && visible.count > 1 { hidden.insert(id) }
	}
}

struct TabEditor: View {
	@AppStorage private var data: Data

	init(id: UUID, defaults: UserDefaults) {
		_data = AppStorage(wrappedValue: Data(), TabLayout.key(id), store: defaults)
	}

	var body: some View {
		let layout = TabLayout.read(data)
		List {
			Section {
				ForEach(layout.order.compactMap(RadarrTab.init(rawValue:)), id: \.self) { tab in
					Button {
						var updated = layout
						updated.toggle(tab.rawValue)
						save(updated)
					} label: {
						HStack {
							Label(tab.rawValue.capitalized, systemImage: tab.icon)
							Spacer()
							Image(systemName: layout.hidden.contains(tab.rawValue) ? "circle" : "checkmark.circle.fill")
						}
					}
					.accessibilityValue(layout.hidden.contains(tab.rawValue) ? "Hidden" : "Visible")
					.disabled(layout.visible == [tab.rawValue])
				}
				.onMove { offsets, index in
					var updated = layout
					updated.order.move(fromOffsets: offsets, toOffset: index)
					save(updated)
				}
			} footer: {
				Text("Tap to show or hide a tab. Drag to reorder. The first visible tab opens by default.")
			}
			Button("Reset Tabs") { data = Data() }
		}
		#if os(iOS)
			.environment(\.editMode, .constant(.active))
		#endif
		.navigationTitle("Tabs")
	}

	private func save(_ layout: TabLayout) { data = (try? JSONEncoder().encode(layout)) ?? Data() }
}

struct RadarrTabs: View {
	let session: RadarrSession
	let name: String
	let menu: AnyView
	@AppStorage private var data: Data
	@State private var selected: RadarrTab

	init(session: RadarrSession, name: String, menu: AnyView, defaults: UserDefaults) {
		self.session = session
		self.name = name
		self.menu = menu
		let key = TabLayout.key(session.installationID)
		_data = AppStorage(wrappedValue: Data(), key, store: defaults)
		let layout = TabLayout.read(defaults.data(forKey: key) ?? Data())
		_selected = State(initialValue: layout.visible.first.flatMap(RadarrTab.init(rawValue:)) ?? .movies)
	}

	var body: some View {
		let visible = TabLayout.read(data).visible.compactMap(RadarrTab.init(rawValue:))
		TabView(selection: $selected) {
			ForEach(visible, id: \.self) { tab in
				Tab(tab.rawValue.capitalized, systemImage: tab.icon, value: tab) {
					ModuleStack(menu: menu) {
						switch tab {
						case .movies:
							ContentUnavailableView {
								Label("Connection Saved", systemImage: "checkmark.circle")
							} description: {
								Text("Movie browsing isn’t available in this version.")
							} actions: {
								NavigationLink("Connection Settings") { ConnectionForm(session: session, name: name) }
							}
							.navigationTitle(name)
						}
					}
				}
			}
		}
		.onChange(of: visible) { _, tabs in
			if !tabs.contains(selected) { selected = tabs.first ?? .movies }
		}
	}
}
