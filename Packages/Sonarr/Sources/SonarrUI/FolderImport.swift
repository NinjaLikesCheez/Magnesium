import SonarrAPI
import SwiftUI

struct FolderImport: View {
	let library: Library
	@State private var defaults = AddPreferences()
	@State private var type = "standard"
	@State private var rows: [FolderMatch] = []
	@State private var profiles: [Named] = []
	@State private var tags: [Named] = []
	@State private var busy = false
	@State private var review = false
	@State private var message = ""
	private var chosen: [FolderMatch] { rows.filter { $0.choice != nil } }
	var body: some View {
		Form {
			if busy { ProgressView() }
			if !message.isEmpty { Text(message) }
			Section("Defaults") { settings($defaults, $type) }
			ForEach($rows) { $row in
				Section {
					SonarrDisclosure(LocalizedStringKey(row.path)) {
						TextField("Search", text: $row.term)
						Button("Find Matches") { Task { await search(row.path) } }
						ForEach(row.hits) { hit in
							let exists = hit.installed(in: library.shows ?? []) != nil
							Button("\(hit.record.title) (\(hit.record.year ?? 0)) · \(hit.id)\(exists ? " · In library":"")") {
								row.choice = hit
							}.disabled(exists)
						}
						Button("Skip") { row.choice = nil }
						if row.override != nil {
							settings(
								Binding(get: { row.override ?? defaults }, set: { row.override = $0 }),
								Binding(get: { row.type ?? type }, set: { row.type = $0 }))
							Button("Use Defaults") {
								row.override = nil; row.type = nil
							}
						} else {
							Button("Override Defaults") {
								row.override = defaults; row.type = type
							}
						}
					}
					Text(row.choice?.record.title ?? "Skipped")
				}
			}
			Section("Import in place · \(library.serverName)") {
				ForEach(chosen) { row in
					Text((row.choice?.record.title ?? "") + " · " + row.path)
				}
				if Set(chosen.compactMap { $0.choice?.id }).count != chosen.count {
					Text("Duplicate TVDB match. Skip or rematch one folder.")
				}
				Button("Import \(chosen.count) Series") { review = true }.disabled(
					chosen.isEmpty || Set(chosen.compactMap { $0.choice?.id }).count != chosen.count)
			}
		}.navigationTitle("Import Folders").disabled(busy).task { await load() }
			.confirmationDialog(
				"Use these folders without moving files or starting searches?", isPresented: $review, titleVisibility: .visible
			) {
				Button("Import") { Task { await load(submit: true) } }
			}
	}
	@ViewBuilder private func settings(_ options: Binding<AddPreferences>, _ kind: Binding<String>) -> some View {
		Picker("Profile", selection: options.profileID) {
			Text("Choose").tag(nil as Int?)
			ForEach(profiles.compactMap(\.id), id: \.self) { id in
				Text(profiles.first { $0.id == id }?.name ?? "#\(id)").tag(Optional(id))
			}
		}
		Picker("Monitoring", selection: options.monitor) {
			ForEach(MonitorPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
		}
		Picker("Type", selection: kind) { ForEach(["standard", "daily", "anime"], id: \.self) { Text($0).tag($0) } }
		Toggle("Season folders", isOn: options.seasonFolder)
		TagPicker(tags: tags, selection: options.tags, source: library.client)
	}
	private func search(_ path: String) async {
		guard let index = rows.firstIndex(where: { $0.path == path }), !busy else { return }
		busy = true; defer { busy = false }
		rows[index].choice = nil
		let hits = try? await library.client.lookup(rows[index].term)
		rows[index].hits = hits ?? []
		message = hits == nil ? "Search failed. Try again." : hits?.isEmpty == true ? "No matches. Try another title." : ""
	}
	private func load(submit: Bool = false) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		let client = library.client
		if submit {
			try? await client.importFolders(chosen, defaults: defaults, type: type)
			await library.refresh(); library.monitoringRevision = UUID()
		}
		do {
			profiles = try await client.profiles(); tags = try await client.tags()
			let roots = try await client.roots()
			var seen = Set<String>()
			var next: [FolderMatch] = []
			var duplicates = false
			for root in roots where root.accessible != false {
				for folder in root.unmappedFolders ?? [] {
					guard seen.insert(folder.path).inserted else { duplicates = true; continue }
					next.append(rows.first { $0.path == folder.path } ?? FolderMatch(folder: folder, root: root.path))
				}
			}
			if submit {
				let failed = chosen.filter { row in
					!(library.shows ?? []).contains { $0.tvdbId == row.choice?.id && $0.path == row.path }
				}
				message = failed.isEmpty ? "Import verified." : "Not verified: " + failed.map(\.path).joined(separator: ", ")
			}
			rows = next
			if duplicates { message += " Repeated paths cannot be imported." }
			if rows.isEmpty { message += " No unmapped folders." }
		} catch { message = "Unable to verify folders. Refresh before importing." }
	}
}
