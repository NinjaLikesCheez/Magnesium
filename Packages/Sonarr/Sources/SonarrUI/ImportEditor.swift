import SonarrAPI
import SwiftUI

struct FileGroup: Identifiable {
	let id = UUID()
	let rows: [ImportRow]
}

struct ImportEditor: View {
	let library: Library
	let model: Discovery
	let files: FileGroup
	@Environment(\.dismiss) private var dismiss
	@State private var showID: Int?
	@State private var season: Int?
	@State private var matches = Set<Int>()
	@State private var available: [Episode] = []
	@State private var qualities: [QualityOption] = []
	@State private var qualityID: Int?
	@State private var languages: [Named] = []
	@State private var languageIDs = Set<Int>()
	@State private var flags: [Named] = []
	@State private var bits = 0
	@State private var changeFlags = false
	@State private var changeGroup = false
	@State private var group = ""
	@State private var kind = ""
	@State private var busy = false
	@State private var problem: String?
	private var commonSeries: Int? {
		let ids = Set(files.rows.map { $0.series?.id })
		return ids.count == 1 ? files.rows.first?.series?.id : nil
	}
	private var selectedSeries: Int? { showID ?? commonSeries }
	private var edits: ImportEdits {
		var result = ImportEdits()
		result.series = library.shows?.first { $0.id == showID }
		result.season = season
		result.episodes = matches.isEmpty ? nil : matches
		result.group = changeGroup ? group : nil
		result.releaseType = kind.isEmpty ? nil : kind
		result.quality = qualities.first { $0.quality.id == qualityID }?.quality
		result.languages =
			languageIDs.isEmpty ? nil : languages.filter { item in item.id.map(languageIDs.contains) == true }
		result.flags = changeFlags ? bits : nil
		return result
	}
	var body: some View {
		NavigationStack {
			Form {
				if let problem { Text(problem).foregroundStyle(.red) }
				Section {
					Text("Only the values you change apply to these \(files.rows.count) files. Rechecking does not import files.")
					DisclosureGroup("Current matches") { ForEach(files.rows) { ImportLabel(row: $0) } }
				}
				Section("Match") {
					Picker("Series", selection: $showID) {
						Text("Keep Original").tag(Int?.none)
						ForEach(library.shows ?? []) { Text($0.title).tag(Optional($0.id)) }
					}.onChange(of: showID) {
						season = nil; matches = []; available = []
					}
					if selectedSeries != nil {
						Picker("Season", selection: $season) {
							Text("Keep or Detect").tag(Int?.none)
							ForEach(Set(available.map(\.seasonNumber)).sorted(), id: \.self) { number in
								Text(number == 0 ? "Specials" : "Season \(number)").tag(Optional(number))
							}
						}.onChange(of: season) { matches = [] }
						DisclosureGroup("Episodes (\(matches.count) chosen)") {
							ForEach(available.filter { season == nil || $0.seasonNumber == season }) { episode in
								Toggle(episode.activityTitle(type: nil), isOn: member($matches, episode.id))
							}
						}
					}
				}
				metadata
			}
			.disabled(busy)
			.navigationTitle("Correct Matches")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
			.safeAreaInset(edge: .bottom) {
				Button {
					guard !busy else { return }
					busy = true
					let update = edits
					Task {
						if await model.recheck(files.rows, edits: update, client: library.client) {
							dismiss()
						} else {
							problem = "Recheck failed. Check the match and try again."
						}
						busy = false
					}
				} label: {
					Text(busy ? "Checking…" : "Recheck Matches").frame(maxWidth: .infinity)
				}
				.buttonStyle(.borderedProminent).controlSize(.large).padding().background(.bar)
				.disabled(busy || (showID == nil && files.rows.contains { $0.series == nil }))
			}
			.task(id: showID) {
				guard let selectedSeries else { return }
				do {
					let rows = try await library.client.episodes(selectedSeries)
					if !Task.isCancelled {
						available = rows.sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
					}
				} catch { if !Task.isCancelled { problem = "Could not load the episodes." } }
			}
			.task { await load() }
		}.interactiveDismissDisabled(busy)
	}
	@ViewBuilder private var metadata: some View {
		Section("File") {
			Picker("Quality", selection: $qualityID) {
				Text("Keep Original").tag(Int?.none)
				ForEach(qualities.compactMap(\.quality.id), id: \.self) { id in
					Text(qualities.first { $0.quality.id == id }?.quality.name ?? "#\(id)").tag(Optional(id))
				}
			}
			DisclosureGroup("Languages (\(languageIDs.count) chosen)") {
				ForEach(languages.compactMap(\.id), id: \.self) { id in
					Toggle(languages.first { $0.id == id }?.name ?? "#\(id)", isOn: member($languageIDs, id))
				}
			}
			Toggle("Set Release Group", isOn: $changeGroup)
			if changeGroup { TextField("Release Group", text: $group) }
			Picker("Release Type", selection: $kind) {
				Text("Keep Original").tag("")
				Text("Single Episode").tag("singleEpisode")
				Text("Multi-Episode").tag("multiEpisode")
				Text("Season Pack").tag("seasonPack")
				Text("Unknown").tag("unknown")
			}
			Toggle("Replace Indexer Flags", isOn: $changeFlags)
			if changeFlags {
				ForEach(flags.compactMap(\.id).filter { $0 > 0 }, id: \.self) { id in
					Toggle(
						flags.first { $0.id == id }?.name ?? "#\(id)",
						isOn: Binding(get: { bits & id == id }, set: { bits = $0 ? bits | id : bits & ~id }))
				}
			}
		}
	}
	private func member(_ set: Binding<Set<Int>>, _ id: Int) -> Binding<Bool> {
		Binding(
			get: { set.wrappedValue.contains(id) },
			set: { enabled in
				if enabled { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
			})
	}
	private func load() async {
		let client = library.client
		if library.shows == nil { await library.refresh() }
		async let names: [Named]? = try? client.get("language")
		async let profiles: [QualityOption]? = try? client.get("qualitydefinition")
		async let options: [Named]? = try? client.get("indexerflag")
		languages = await names ?? []
		qualities = await profiles ?? []
		flags = await options ?? []
		if flags.isEmpty || languages.isEmpty || qualities.isEmpty { problem = "Some server options could not be loaded." }
	}
}
