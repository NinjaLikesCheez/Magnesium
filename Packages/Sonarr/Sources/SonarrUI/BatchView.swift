import SonarrAPI
import SwiftUI

struct BatchView: View {
	let library: Library
	let matches: [Series]
	@State private var ids: Set<Int> = []
	@State private var search = ""
	@State private var draft = BatchEdit()
	@State private var profiles: [Named] = []
	@State private var roots: [RootFolder] = []
	@State private var tags: [Named] = []
	@State private var busy = false
	@State private var message = ""
	@State private var review = false
	private var selected: [Series] { matches.filter { ids.contains($0.id) } }
	private var visible: [Series] { matches.filter { search.isEmpty || $0.title.localizedStandardContains(search) } }
	private func option(_ key: String) -> Binding<String> {
		Binding(get: { draft.fields[key] ?? "" }, set: { draft.fields[key] = $0 })
	}
	private func picker(_ name: String, _ key: String, _ choices: [String], current: [String] = []) -> some View {
		Picker(name, selection: option(key)) {
			Text(Set(current).count > 1 ? "Mixed · Keep" : "Keep").tag("")
			ForEach(choices, id: \.self) { value in
				Text(value == "true" ? "On" : value == "false" ? "Off" : value.capitalized).tag(value)
			}
		}
	}
	var body: some View {
		Form {
			if !message.isEmpty { Text(message) }
			Section("\(ids.count) selected · \(ids.subtracting(visible.map(\.id)).count) hidden") {
				Button("Select Visible") { ids.formUnion(visible.map(\.id)) }
				Button("Select All \(matches.count) Matches") { ids = Set(matches.map(\.id)) }
				Button("Clear Selection") { ids = [] }
			}
			if !ids.isEmpty {
				Section("Episode monitoring") {
					picker("Season pass", "preset", MonitorPreset.allCases.map(\.rawValue))
				}
				if option("preset").wrappedValue.isEmpty { settings }
				Section("Review on \(library.serverName)") {
					ForEach(selected) { show in
						VStack(alignment: .leading) {
							Text(show.title); Text(show.path ?? "").font(.caption)
						}
					}
					NavigationLink("Review Renames") { OrganizeView(library: library, shows: selected) }
					NavigationLink("Remove Selected Series") { RemoveShows(library: library, shows: selected) }
					Button("Apply Changes") { review = true }.disabled((try? draft.payload(ids)) == nil)
				}
			}
			Section("Series") {
				ForEach(visible) { show in
					Button {
						if !ids.insert(show.id).inserted { ids.remove(show.id) }
					} label: {
						Label(show.title, systemImage: ids.contains(show.id) ? "checkmark.circle.fill" : "circle")
					}
				}
			}
		}.navigationTitle("Manage Series").searchable(text: $search).disabled(busy)
			.task {
				profiles = (try? await library.client.profiles()) ?? []
				tags = (try? await library.client.tags()) ?? []
				roots = (try? await library.client.roots()) ?? []
			}
			.confirmationDialog(
				"Change \(ids.count) series on \(library.serverName)?", isPresented: $review, titleVisibility: .visible
			) {
				Button("Confirm Changes") { Task { await submit() } }
			} message: {
				Text(moving ? "Move files to \(option("rootFolderPath").wrappedValue)" : "No files will be moved.")
			}
	}
	private var moving: Bool {
		draft.move && !option("rootFolderPath").wrappedValue.isEmpty && option("preset").wrappedValue.isEmpty
	}
	private var settings: some View {
		Section("Changes") {
			Picker("Quality profile", selection: option("qualityProfileId")) {
				Text(Set(selected.map(\.qualityProfileId)).count > 1 ? "Mixed · Keep" : "Keep").tag("")
				ForEach(profiles.compactMap(\.id), id: \.self) { id in
					Text(profiles.first { $0.id == id }?.name ?? "#\(id)").tag(String(id))
				}
			}
			picker("Series type", "seriesType", ["standard", "daily", "anime"], current: selected.compactMap(\.seriesType))
			picker("Monitor", "monitored", ["true", "false"], current: selected.map { String($0.monitored) })
			picker("New seasons", "monitorNewItems", ["all", "none"], current: selected.compactMap(\.monitorNewItems))
			picker("Season folders", "seasonFolder", ["true", "false"])
			picker("Tags", "applyTags", ["add", "remove", "replace"])
			if !option("applyTags").wrappedValue.isEmpty {
				TagPicker(tags: tags, selection: $draft.tags, source: library.client)
			}
			Picker("Root folder", selection: option("rootFolderPath")) {
				Text("Keep").tag("")
				ForEach(roots) { Text($0.path).tag($0.path) }
			}
			if !option("rootFolderPath").wrappedValue.isEmpty { Toggle("Move existing files", isOn: $draft.move) }
		}
	}
	private func submit() async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		do {
			try await library.client.updateBatch(selected, draft: draft)
			message = moving ? "Move requested. Check Activity for completion." : "Changes accepted."
			ids = []; draft = BatchEdit()
		} catch { message = "Not all changes were confirmed. Check the refreshed library before retrying." }
		await library.refresh()
		library.monitoringRevision = UUID(); library.activityRevision = UUID()
	}
}
