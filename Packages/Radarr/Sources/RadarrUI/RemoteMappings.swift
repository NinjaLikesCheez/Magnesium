import RadarrAPI
import SwiftUI

struct RemoteMappings: View {
	let session: RadarrSession
	let name: String
	@State private var selection: RemoteMapping?
	private var model: MappingModel { session.mappings }

	var body: some View {
		List {
			Section {
				if model.busy { ProgressView("Checking mappings…") }
				if let message = model.message { Text(message) }
				if model.unresolved {
					Button("I’ve Reviewed the List") { model.acknowledge() }.disabled(model.stale || model.busy)
				}
				if model.rows?.isEmpty == true { Text("No path mappings configured") }
				Button("Add Mapping", systemImage: "plus") { selection = RemoteMapping() }.disabled(!model.ready)
			} header: {
				Text(verbatim: name).textCase(nil)
			} footer: {
				Text("Translate the folder a download client reports into the folder Radarr can access.")
			}
			ForEach(model.rows ?? []) { row in
				Section {
					LabeledContent("Download client", value: row.remotePath)
					LabeledContent("Radarr", value: row.localPath)
					if let hosts = model.hosts, !row.hasClient(in: hosts) {
						Label("No matching download client host", systemImage: "exclamationmark.triangle")
					}
					Button("Edit Mapping") { selection = row }.disabled(!model.ready)
						.accessibilityLabel("Edit mapping for \(row.host), \(row.remotePath)")
				} header: { Text(verbatim: row.host).textCase(nil) }
			}
		}
		.privacySensitive()
		.navigationTitle("Remote Path Mappings")
		.toolbar {
			Button("Refresh mappings", systemImage: "arrow.clockwise") { Task { await model.refresh() } }.disabled(model.busy)
		}
		.task { await model.refresh() }
		.refreshable { await model.refresh() }
		.sheet(item: $selection) { row in
			NavigationStack {
				MappingEditor(session: session, name: name, original: row.id == 0 ? nil : row, draft: row)
			}
		}
	}
}

private struct MappingEditor: View {
	let session: RadarrSession
	let name: String
	let original: RemoteMapping?
	@State var draft: RemoteMapping
	@State private var browsing = false
	@State private var confirming = false
	@State private var removing = false
	@Environment(\.dismiss) private var dismiss
	private var model: MappingModel { session.mappings }

	var body: some View {
		Form {
			Section("Download Client") {
				TextField("Host", text: $draft.host)
				if let hosts = model.hosts {
					if !hosts.isEmpty {
						Menu("Choose Client Host") {
							ForEach(Set(hosts).sorted(), id: \.self) { host in Button(host) { draft.host = host } }
						}
					}
					if !draft.host.isEmpty && !draft.hasClient(in: hosts) { Text("No matching client host") }
				}
				TextField("Remote folder", text: $draft.remotePath)
			}
			Section("Radarr") {
				TextField("Local folder", text: $draft.localPath)
				Button(browsing ? "Hide Browser" : "Browse Radarr Folders") { browsing.toggle() }
			}
			if browsing {
				FolderBrowser(model: session.rootFolders, adding: false) { path in
					Button("Use \(path)") { draft.localPath = path; browsing = false }
				}
				if session.rootFolders.problem == .browse { Text("Couldn’t browse this folder.") }
			}
			Section {
				if let message = model.message { Text(message) }
				if !draft.valid {
					Text("Enter a client host and two absolute folder paths, including a drive or share on Windows.")
				} else if draft.conflicts(with: model.rows ?? []) {
					Text("This remote folder overlaps another mapping on this host.")
				} else {
					Button("Save Mapping") { removing = false; confirming = true }.disabled(draft == original || !model.ready)
				}
				if original != nil {
					Button("Remove Mapping", role: .destructive) { removing = true; confirming = true }.disabled(!model.ready)
				}
				if model.busy { ProgressView() }
			}
		}
		.privacySensitive()
		.autocorrectionDisabled()
		#if os(iOS) || os(visionOS)
			.textInputAutocapitalization(.never)
		#endif
		.disabled(model.busy)
		.interactiveDismissDisabled(model.busy)
		.navigationTitle(original == nil ? "New Mapping" : "Edit Mapping")
		.toolbar { Button("Close") { dismiss() }.disabled(model.busy) }
		.confirmationDialog("\(removing ? "Remove" : "Save") mapping on \(name)?", isPresented: $confirming,
			titleVisibility: .visible, presenting: removing ? original : draft
		) { row in
			Button(removing ? "Remove" : "Save", role: removing ? .destructive : nil) {
				Task { if await model.change(row, original: original, removing: removing) || model.unresolved { dismiss() } }
			}
		} message: { row in
			Text("\(row.host): \(row.remotePath) → \(row.localPath). This affects future imports. No files move or import now.")
		}
	}
}
