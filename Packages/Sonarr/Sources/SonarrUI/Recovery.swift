import SonarrAPI
import SwiftUI
import UniformTypeIdentifiers

struct Recovery: View {
	let client: Client
	let server: String
	let rows: [Wire]
	let changed: () -> Void
	@State private var selected: Wire?
	@State private var file: URL?
	@State private var importing = false
	@State private var review = false
	@State private var busy = false
	@State private var submitted = false
	@State private var message = ""
	private var source: String { file?.lastPathComponent ?? selected?["name"].string ?? "" }
	var body: some View {
		Form {
			Section(server) {
				Text("Restore replaces server data and may change credentials. Uploading starts recovery immediately.")
				Text("Keep another backup and plan for a restart. Reconnect in settings if the API key changes.")
			}
			if !message.isEmpty { Text(message) }
			if busy { ProgressView() }
			if submitted {
				Button("Reconnect and Reload") { changed() }
			} else {
				Section("Server backups") {
					ForEach(rows.indices, id: \.self) { index in
						Button(rows[index]["name"].string) {
							selected = rows[index]; file = nil
						}
					}
				}
				#if !os(tvOS)
					Button("Select ZIP, DB or XML") { importing = true }
						.fileImporter(
							isPresented: $importing, allowedContentTypes: [.zip, .xml, UTType(filenameExtension: "db") ?? .data]
						) { result in
							file = try? result.get(); selected = nil
						}
				#endif
				if !source.isEmpty {
					Text(source)
					Button("Review Restore", role: .destructive) { review = true }
				}
			}
		}.disabled(busy).interactiveDismissDisabled(busy).navigationTitle("Recovery")
			.confirmationDialog("Overwrite \(server) with \(source)?", isPresented: $review, titleVisibility: .visible) {
				Button(file == nil ? "Restore and Restart" : "Upload and Restore Now", role: .destructive) {
					Task { await restore() }
				}
			}
	}
	private func restore() async {
		guard !submitted, !busy else { return }
		busy = true; defer { busy = false }
		do {
			let before = try await client.hostStatus()
			submitted = true
			let restart: Bool
			if let file {
				restart = try await client.restoreUpload(file)
			} else if let selected {
				restart = try await client.restoreServer(selected)
			} else {
				return
			}
			message = restart ? "Restart requested. Checking server identity." : "Restore accepted. Checking server identity."
			for _ in 0..<12 {
				try await Task.sleep(for: .seconds(5))
				if let after = try? await client.hostStatus(), after.instanceName == before.instanceName,
					!restart || (after.started != nil && after.started != before.started) {
					message = "Server reachable. Reconnect to load restored data."
					return
				}
			}
			message = "Server identity not verified. Check Sonarr and reconnect before retrying."
		} catch { message = "Recovery not verified. Check the archive, server status and credentials before retrying." }
	}
}
