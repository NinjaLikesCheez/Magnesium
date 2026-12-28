import SonarrAPI
import SwiftUI

struct RemotePaths: View {
	let client: Client
	let server: String
	@State private var mappings = ServerSnapshot<[PathMapping]>()
	@State private var hosts: [String] = []
	@State private var editor: PathMapping?
	var body: some View {
		List {
			ServerSection(title: "Download client → Sonarr", snapshot: mappings, refresh: refresh) { items in
				if items.isEmpty { Text("No mappings configured") }
				ForEach(items) { item in
					Button {
						editor = item
					} label: {
						VStack(alignment: .leading, spacing: 6) {
							Text(item.host).font(.headline)
							Label(item.remotePath, systemImage: "arrow.down.circle")
							Label(item.localPath, systemImage: "folder")
						}.foregroundStyle(.primary)
					}
				}
			}
			Button("Add Mapping", systemImage: "plus") { editor = PathMapping() }
		}.navigationTitle("Remote Paths")
			.task {
				await refresh(); hosts = (try? await client.knownHosts()) ?? []
			}
			.refreshable { await refresh() }
			.sheet(
				item: $editor, onDismiss: { Task { await refresh() } },
				content: { item in
					MappingForm(client: client, server: server, hosts: hosts, original: item, draft: item)
				})
	}
	private func refresh() async { await mappings.refresh { try await client.mappings() } }
}

private struct MappingForm: View {
	let client: Client
	let server: String
	let hosts: [String]
	let original: PathMapping
	@State var draft: PathMapping
	@State private var browsing = false
	@State private var deleting = false
	@State private var busy = false
	@State private var uncertain = false
	@State private var message: String?
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		NavigationStack {
			Form {
				if let message { Text(message) }
				Section("Download client") {
					if !hosts.isEmpty {
						Menu("Known Hosts") { ForEach(hosts, id: \.self) { host in Button(host) { draft.host = host } } }
					}
					TextField("Host", text: $draft.host)
					TextField("Remote folder", text: $draft.remotePath)
				}
				Section("Sonarr host") {
					TextField("Local folder", text: $draft.localPath)
					Button("Browse Folders") { browsing = true }
				}
				if draft.complete {
					Section("Example translation") {
						Text(draft.example(draft.remotePath))
						Label(draft.example(draft.localPath), systemImage: "arrow.turn.down.right")
						Text("Saving changes path translation. It does not retry a download.").font(.footnote)
					}
				}
				Button("Save Mapping") { Task { await change(false) } }.buttonStyle(.borderedProminent)
					.disabled(!draft.complete || draft == original || uncertain)
				if original.id != nil {
					Button("Delete Mapping", role: .destructive) { deleting = true }.disabled(uncertain)
				}
				if busy { ProgressView() }
			}
			.autocorrectionDisabled()
			#if os(iOS) || os(visionOS)
				.textInputAutocapitalization(.never)
			#endif
			.navigationTitle("Path Mapping")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			.disabled(busy).interactiveDismissDisabled(busy)
			.sheet(isPresented: $browsing) { FolderPicker(client: client) { draft.localPath = $0 } }
			.confirmationDialog("Delete mapping on \(server)?", isPresented: $deleting, titleVisibility: .visible) {
				Button("Delete Mapping", role: .destructive) { Task { await change(true) } }
			} message: {
				Text("\(original.host): \(original.remotePath) → \(original.localPath). Imports may stop working.")
			}
		}
	}
	private func change(_ delete: Bool) async {
		guard !busy, !uncertain else { return }
		busy = true
		defer { busy = false }
		do {
			try await client.saveMapping(delete ? original : draft, original: original, delete: delete)
			dismiss()
		} catch Failure.validation(let issues) {
			message =
				issues.compactMap { $0.errorMessage.map(HistoryEvent.safe) }.first ?? "Check for duplicate or invalid paths."
		} catch {
			uncertain = true
			message = "Change not confirmed. Close to reload mappings before trying again."
		}
	}
}
