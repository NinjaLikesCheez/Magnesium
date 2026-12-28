import SonarrAPI
import SwiftUI

struct BackupsView: View {
	let client: Client
	let jobs: Jobs
	let server: String
	let changed: () -> Void
	@State private var rows: [Wire] = []
	@State private var busy = false
	@State private var message = ""
	@State private var removal: Wire?
	@State private var export: URL?
	@State private var download: Task<Void, Never>?
	var body: some View {
		List {
			Section(server) {
				Text("Archives contain credentials. Export only to secure storage.")
				if busy { ProgressView() }
				if !message.isEmpty { Text(message) }
				Button("Create Backup") { Task { await run(create: true) } }
				NavigationLink("Recovery") { Recovery(client: client, server: server, rows: rows, changed: changed) }
				NavigationLink("Backup Schedule") {
					ServerPreferences(client: client, server: server, section: .host, backupOnly: true)
				}
				Button("Refresh") { Task { await run() } }
			}
			#if !os(tvOS)
				if let export {
					ShareLink("Export Selected Archive", item: export)
					Button("Discard Temporary Copy") { discard() }
				}
			#endif
			ForEach(rows.indices, id: \.self) { index in
				let row = rows[index]
				Section(row["name"].string) {
					Text(row["type"].string + " · " + row["time"].string)
					Text(row["size"].string + " bytes")
					#if !os(tvOS)
						Button("Prepare Secure Export") {
							download = Task { await prepare(row) }
						}
					#endif
					Button("Delete Backup", role: .destructive) { removal = row }
				}
			}
		}.navigationTitle("Backups").disabled(busy)
			.task { await run() }
			.onDisappear {
				download?.cancel(); discard()
			}
			.confirmationDialog(
				"Delete backup from \(server)?",
				isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), titleVisibility: .visible,
				presenting: removal
			) { row in
				Button("Delete", role: .destructive) { Task { await run(delete: row) } }
			} message: { row in
				Text(row["name"].string + (rows.count == 1 ? " · Last available backup" : ""))
			}
	}
	private func discard() { if let export { try? FileManager.default.removeItem(at: export) }; export = nil }
	private func prepare(_ item: Wire) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		discard()
		do { export = try await client.exportBackup(item); if Task.isCancelled { discard() } } catch {
			message = "Download not verified. Refresh the backup list."
		}
	}
	private func run(create: Bool = false, delete: Wire? = nil) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		do {
			message = ""
			let before = try await client.backups()
			if create {
				var job = try await client.submit(.backup)
				jobs.trackImport(job)
				while job.pending {
					try await Task.sleep(for: .seconds(3))
					job = try await client.command(job.id)
				}
				rows = try await client.backups()
				let found = rows.contains { !before.contains($0) }
				message = found && job.status == "completed" ? "New backup verified." : "Backup not verified: " + job.status
			} else if let delete {
				try await client.deleteBackup(delete)
				rows = try await client.backups()
				message = rows.contains(delete) ? "Still present." : "Backup removed."
			} else {
				rows = before
			}
		} catch { message = "Backup request not confirmed."; rows = (try? await client.backups()) ?? [] }
	}
}
