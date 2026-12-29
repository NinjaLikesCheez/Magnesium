import SonarrAPI
import SwiftUI

extension ProviderType {
	func label(_ key: String) -> String {
		switch key {
		case "enableRss": "RSS"
		case "enableAutomaticSearch": "Automatic search"
		case "enableInteractiveSearch": "Interactive search"
		case "enable": "Enabled"
		case "removeCompletedDownloads": "Remove completed downloads"
		case "removeFailedDownloads": "Remove failed downloads"
		case "enableAutomaticAdd": "Automatic add"
		default: key
		}
	}
}

struct ProviderBulkView: View {
	let client: Client
	let server: String
	let type: ProviderType
	let items: [Provider]
	@State private var ids = Set<Int>()
	@State private var changes: [String: Wire] = [:]
	@State private var deleting = false
	@State private var reviewing = false
	@State private var busy = false
	@State private var uncertain = false
	@Environment(\.dismiss) private var dismiss
	private var selected: [Provider] { items.filter { ids.contains($0.serverID ?? -1) } }
	var body: some View {
		Form {
			if uncertain { Text("Request not verified. Close and check the refreshed list. No automatic retry.") }
			Section("Select providers") {
				ForEach(items) { item in
					if let id = item.serverID {
						Toggle(
							item.title,
							isOn: Binding(
								get: { ids.contains(id) },
								set: { enabled in
									if enabled { ids.insert(id) } else { ids.remove(id) }
									changes.removeAll()
								}))
					}
				}
			}
			if !selected.isEmpty {
				Section("Changes") {
					ForEach(type.switches, id: \.self) { key in
						Picker(
							type.label(key),
							selection: Binding(
								get: { changes[key]?.string ?? "" },
								set: { choice in
									changes[key] = Bool(choice).map(Wire.flag)
								})
						) {
							Text("Unchanged").tag("")
							Text("On").tag("true")
							Text("Off").tag("false")
						}.disabled(!selected.allSatisfy { type.supports(key, resource: $0.resource) })
					}
					if type == .importlist {
						ListTargets(client: client, values: $changes, bulk: true)
					} else {
						Picker(
							"Priority",
							selection: Binding(
								get: { changes["priority"]?.integer ?? 0 },
								set: { value in
									changes["priority"] = value == 0 ? nil : .int(value)
								})
						) {
							Text("Unchanged").tag(0)
							ForEach(1...50, id: \.self) { Text(String($0)).tag($0) }
						}
					}
				}
				Button("Review Changes") {
					deleting = false; reviewing = true
				}.disabled(changes.isEmpty || uncertain)
				Button("Delete Selected", role: .destructive) {
					deleting = true; reviewing = true
				}.disabled(uncertain)
			}
		}
		.navigationTitle("Bulk Edit")
		.disabled(busy).interactiveDismissDisabled(busy)
		.confirmationDialog("Confirm on \(server)", isPresented: $reviewing, titleVisibility: .visible) {
			Button(deleting ? "Delete Configurations" : "Apply Changes", role: .destructive) { Task { await submit() } }
		} message: {
			let change = changes.keys.sorted().map { type.label($0) + ": " + (changes[$0]?.string ?? "") }.joined(
				separator: ", ")
			Text(
				selected.map(\.title).joined(separator: ", ") + "\n"
					+ (deleting ? "Remove configurations, not downloads." : change))
		}
	}
	private func submit() async {
		guard !busy, !uncertain else { return }
		busy = true
		defer { busy = false }
		do {
			try await client.bulkProviders(type, items: selected, changes: changes, delete: deleting)
			dismiss()
		} catch { uncertain = true }
	}
}
