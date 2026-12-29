import SonarrAPI
import SwiftUI

struct LogsView: View {
	let client: Client
	let jobs: Jobs
	let server: String
	@State private var section = Diagnostic.events
	@State private var level = "info"
	@State private var rows: [Wire] = []
	@State private var page = 0
	@State private var more = false
	@State private var preview = ""
	@State private var message = ""
	@State private var busy = false
	@State private var review = false
	var body: some View {
		List {
			Picker("Source", selection: $section) {
				Text("Events").tag(Diagnostic.events)
				Text("Application").tag(Diagnostic.application)
				Text("Updates").tag(Diagnostic.updates)
			}
			if section == .events {
				Picker("Minimum severity", selection: $level) {
					ForEach(["fatal", "error", "warn", "info", "debug", "trace"], id: \.self) { Text($0).tag($0) }
				}
			}
			if busy { ProgressView() }
			if !message.isEmpty { Text(message) }
			Button("Refresh") { Task { await load() } }
			if !preview.isEmpty {
				Section("Sanitized preview · first 256 KB") {
					Text(preview).font(.caption.monospaced())
					Text("Check for private details before sharing.")
					#if !os(tvOS)
						ShareLink("Share Preview", item: preview)
					#endif
					Button("Close Preview") { preview = "" }
				}
			}
			ForEach(rows.indices, id: \.self) { index in
				let row = rows[index]
				if section == .events {
					SonarrDisclosure(LocalizedStringKey(Diagnostic.safe(row["time"].string + " · " + row["level"].string))) {
						ForEach(["logger", "message", "exception"], id: \.self) { key in
							Text(Diagnostic.safe(row[key].string))
						}
					}
				} else {
					let name = row["filename"].string
					Button(name) { Task { await show(name) } }
				}
			}
			if more { Button("Load Older Events") { Task { await load(next: true) } } }
			Button(section.clear.name, role: .destructive) { review = true }
		}.disabled(busy).navigationTitle("Diagnostics")
			.task(id: section.rawValue + level) { await load() }
			.confirmationDialog(
				"Clear only \(section.rawValue) on \(server)?", isPresented: $review, titleVisibility: .visible
			) {
				Button("Confirm " + section.clear.name, role: .destructive) { Task { await clear() } }
			}
	}
	private func show(_ name: String) async {
		busy = true; defer { busy = false }
		preview = ""
		do { preview = try await client.logPreview(name, updates: section == .updates) } catch {
			message = "Preview unavailable. The file may have rotated."
		}
	}
	private func clear() async {
		guard !busy else { return }
		busy = true
		do {
			var job = try await client.submit(section.clear)
			jobs.trackImport(job)
			while job.pending {
				try await Task.sleep(for: .seconds(3))
				job = try await client.command(job.id)
			}
			busy = false; await load(); message = job.name + " · " + job.status
		} catch { message = section.clear.name + " not confirmed."; busy = false }
	}
	private func load(next: Bool = false) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		preview = ""; message = ""
		if !next { rows = []; page = 0; more = false }
		do {
			if section == .events {
				let result = try await client.events(page + 1, level: level)
				var seen = Set(rows.compactMap { $0["id"].integer })
				rows += result.records.filter { seen.insert($0["id"].integer ?? -1).inserted }
				page += 1; more = page * 50 < result.totalRecords
				if rows.isEmpty { message = "No events. Database logging may be disabled." }
			} else {
				rows = try await client.logFiles(updates: section == .updates)
			}
		} catch { message = "Could not read diagnostics." }
	}
}
