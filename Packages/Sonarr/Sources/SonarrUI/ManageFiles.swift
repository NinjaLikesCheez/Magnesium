import SonarrAPI
import SwiftUI

struct ManageFiles: View {
	let library: Library
	let show: Series
	@State private var rows: [Wire] = []
	@State private var episodes: [Episode] = []
	@State private var changes = FileChanges()
	@State private var languages: [Wire] = []
	@State private var qualities: [Wire] = []
	@State private var ids: Set<Int> = []
	@State private var busy = false
	@State private var message = ""
	@State private var review = false
	@State private var delete = false
	private var selected: [Wire] { rows.filter { ids.contains($0["id"].integer ?? -1) } }
	private func value(_ key: String, number: Bool = false) -> Binding<String> {
		Binding(
			get: { changes.updates[key].string },
			set: { text in
				changes.updates[key] = text.isEmpty ? .null : number ? Int(text).map(Wire.int) ?? .null : .text(text)
			})
	}
	var body: some View {
		Form {
			if busy { ProgressView() }
			if !message.isEmpty { Text(message) }
			Section(show.title) {
				ForEach(rows.indices, id: \.self) { index in
					let row = rows[index]
					if let id = row["id"].integer {
						Toggle(
							isOn: Binding(get: { ids.contains(id) }, set: { if $0 { ids.insert(id) } else { ids.remove(id) } })
						) {
							VStack(alignment: .leading) {
								Text(row["path"].string).font(.headline)
								Text(row["size"].string + " bytes · " + row["quality"]["quality"]["name"].string)
								Text(
									"Score " + row["customFormatScore"].string
										+ (row["qualityCutoffNotMet"].enabled ? " · Below cutoff" : ""))
								ForEach(episodes.filter { $0.episodeFileId == id }) { episode in
									Text("S\(episode.seasonNumber) E\(episode.episodeNumber)")
								}
							}
						}
					}
				}
			}
			if !selected.isEmpty { editor }
		}.navigationTitle("Episode Files").disabled(busy).task { await load() }
			.confirmationDialog(
				delete
					? "Delete \(ids.count) files from disk? Episodes stay monitored if enabled." : "Update \(ids.count) files?",
				isPresented: $review, titleVisibility: .visible
			) {
				Button(delete ? "Delete Files" : "Apply", role: delete ? .destructive : nil) {
					Task { await load(write: true) }
				}
			} message: {
				Text(selected.map { $0["path"].string }.joined(separator: "\n"))
			}
	}
	private var editor: some View {
		Section("Only changed fields will be applied") {
			Menu("Quality: " + changes.updates["quality"]["name"].string) {
				Button("Keep") { changes.updates["quality"] = .null }
				ForEach(qualities.indices, id: \.self) { index in
					let quality = qualities[index]["quality"]
					Button(quality["name"].string) { changes.updates["quality"] = quality }
				}
			}
			TextField("Revision version", text: value("version", number: true))
			Menu("Replace languages") {
				Button("Keep") { changes.updates["languages"] = .null }
				ForEach(languages.indices, id: \.self) { index in
					let item = languages[index]
					let chosen = changes.updates["languages"].items
					Button((chosen.contains(item) ? "✓ " : "") + item["name"].string) {
						let next = chosen.contains(item) ? chosen.filter { $0 != item } : chosen + [item]
						changes.updates["languages"] = next.isEmpty ? .null : .list(next)
					}
				}
			}
			TextField("Scene name", text: value("sceneName"))
			TextField("Release group", text: value("releaseGroup"))
			TextField("Indexer flags (number)", text: value("indexerFlags", number: true))
			Picker("Release type", selection: value("releaseType")) {
				Text("Keep").tag("")
				Text("Single episode").tag("singleEpisode")
				Text("Multi-episode").tag("multiEpisode")
				Text("Season pack").tag("seasonPack")
			}
			Button("Review Changes") {
				delete = false; review = true
			}
			Button("Delete Files", role: .destructive) {
				delete = true; review = true
			}
		}
	}
	private func load(write: Bool = false) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		let client = library.client
		if write {
			var links: [Int: Int] = [:]
			for episode in episodes where ids.contains(episode.episodeFileId ?? -1) {
				links[episode.id] = episode.episodeFileId
			}
			do {
				try await client.changeFiles(selected, series: show.id, changes: changes, delete: delete, links: links)
				message = "Request accepted. Check refreshed files."
			} catch { message = "Changes not confirmed. Check remaining files." }
			library.activityRevision = UUID(); library.monitoringRevision = UUID()
			await library.refresh()
		}
		do {
			rows = try await client.fileRows(show.id); episodes = try await client.episodes(show.id)
			ids = []; changes = FileChanges()
			languages = (try? await client.get("language")) ?? []
			qualities = (try? await client.get("qualitydefinition")) ?? []
		} catch { rows = []; message = "Cannot verify files." }
	}
}
