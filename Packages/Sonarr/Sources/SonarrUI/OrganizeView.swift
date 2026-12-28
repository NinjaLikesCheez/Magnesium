import SonarrAPI
import SwiftUI

struct OrganizeView: View {
	let library: Library
	let shows: [Series]
	@State private var season: Int?
	@State private var rows: [RenamePreview] = []
	@State private var selected: Set<Int> = []
	@State private var busy = false
	@State private var review = false
	@State private var message = ""
	var body: some View {
		Form {
			Section(library.serverName) {
				ForEach(shows) { Text($0.title) }
				if shows.count == 1, let show = shows.first {
					Button("Refresh Metadata") { Task { await library.jobs.submit(.refresh(show.id)) } }
					Button("Rescan Files on Disk") { Task { await library.jobs.submit(.scan(show.id)) } }
					Picker("Rename scope", selection: $season) {
						Text("Entire show").tag(nil as Int?)
						ForEach(show.seasons ?? [], id: \.seasonNumber) {
							Text("Season \($0.seasonNumber)").tag(Optional($0.seasonNumber))
						}
					}
				}
			}
			if !message.isEmpty { Text(message) }
			if busy { ProgressView() }
			Section("Rename preview") {
				ForEach(rows) { row in
					Toggle(
						isOn: Binding(
							get: { selected.contains(row.id) },
							set: { if $0 { selected.insert(row.id) } else { selected.remove(row.id) } })
					) {
						VStack(alignment: .leading) {
							Text(row.existingPath).foregroundStyle(.secondary); Text(row.newPath)
						}
					}.disabled(shows.count > 1)
				}
				Button("Rename \(selected.count) Files") { review = true }.disabled(selected.isEmpty)
			}
		}.navigationTitle("Organize").disabled(busy)
			.task(id: season) { await load() }
			.confirmationDialog(
				"Rename \(selected.count) files across \(shows.count) series?", isPresented: $review, titleVisibility: .visible
			) {
				Button("Confirm Rename", role: .destructive) { Task { await run() } }
			}
	}
	private func load() async {
		busy = true; defer { busy = false }
		rows = []; selected = []
		do {
			var preview: [RenamePreview] = []
			for show in shows { preview += try await library.client.previewNames(show.id, season: season) }
			rows = preview; selected = Set(rows.map(\.id))
			message = rows.isEmpty ? "No changes proposed." : ""
		} catch { message = "Preview unavailable or conflicting paths. Refresh before renaming." }
	}
	private func run() async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		do {
			var job = try await library.client.organize(
				shows, season: season, preview: rows, ids: selected, all: shows.count > 1)
			library.jobs.trackImport(job)
			while job.pending {
				message = job.message ?? job.status
				try await Task.sleep(for: .seconds(3))
				job = try await library.client.command(job.id)
			}
			await library.refresh(); library.activityRevision = UUID()
			await load()
			message = job.status + " · " + message
		} catch { await load(); message = "Rename not confirmed. Check Activity and review the updated paths." }
	}
}
