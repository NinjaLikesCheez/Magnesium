import SonarrAPI
import SwiftUI

struct ReleasePolicies: View {
	let client: Client
	let server: String
	@State private var profiles = ServerSnapshot<[ReleasePolicy]>()
	@State private var tags: [Named] = []
	@State private var indexers: [Named] = []
	@State private var edit: ReleasePolicy?
	var body: some View {
		List {
			ServerSection(title: "Release restrictions", snapshot: profiles, refresh: refresh) { items in
				if items.isEmpty { Text("No restrictions") }
				ForEach(items) { item in
					HStack {
						Button {
							edit = item
						} label: {
							VStack(alignment: .leading) {
								Text(item.name ?? "Profile").font(.headline)
								Text(item.enabled ? "Enabled" : "Disabled")
								Text(item.tags.isEmpty ? "All series" : "\(item.tags.count) tags").font(.caption)
							}
						}.buttonStyle(.plain)
						Spacer()
						Button("Duplicate", systemImage: "plus.square.on.square") { edit = item.copy }.labelStyle(.iconOnly)
							.buttonStyle(.plain)
					}
				}
			}
			Button("Add Release Profile") { edit = ReleasePolicy() }
		}
		.navigationTitle("Release Profiles")
		.task { await refresh() }
		.refreshable { await refresh() }
		.sheet(
			item: $edit, onDismiss: { Task { await refresh() } },
			content: { item in
				PolicyForm(client: client, server: server, tags: tags, indexers: indexers, original: item, draft: item)
			})
	}
	private func refresh() async {
		await profiles.refresh { try await client.releasePolicies() }
		tags = (try? await client.tags()) ?? []
		indexers = (try? await client.get("indexer")) ?? []
	}
}

private struct PolicyForm: View {
	let client: Client
	let server: String
	let tags: [Named]
	let indexers: [Named]
	let original: ReleasePolicy
	@State var draft: ReleasePolicy
	@Environment(\.dismiss) private var dismiss
	@State private var deleting = false
	@State private var reviewing = false
	@State private var busy = false
	@State private var uncertain = false
	@State private var message: String?
	@State private var errors: [String: String] = [:]
	var body: some View {
		NavigationStack {
			Form {
				if let message { Text(message) }
				Section("Scope") {
					TextField("Profile name", text: Binding(get: { draft.name ?? "" }, set: { draft.name = $0 }))
					Toggle("Enabled", isOn: $draft.enabled)
					Picker("Indexer", selection: $draft.indexerId) {
						Text("All indexers").tag(0)
						if draft.indexerId != 0 && !indexers.contains(where: { $0.id == draft.indexerId }) {
							Text("Unavailable #\(draft.indexerId)").tag(draft.indexerId)
						}
						ForEach(indexers.compactMap(\.id), id: \.self) { id in
							Text(indexers.first { $0.id == id }?.name ?? "#\(id)").tag(id)
						}
					}
					if let problem = errors["indexerid"] { Text(problem).foregroundStyle(.red) }
					TagPicker(tags: tags, selection: $draft.tags, source: client)
					if draft.tags.isEmpty { Text("No tags: applies to every series in scope.") }
					Text("These rules reject releases. They do not change custom format scores.")
				}
				terms("Must contain", "required", $draft.required)
				terms("Must not contain", "ignored", $draft.ignored)
				Text("Use one literal or /regular expression/ per row. Escapes and commas are kept as typed.")
				Button("Save Profile") { reviewing = true }.disabled(!draft.valid || uncertain).buttonStyle(.borderedProminent)
				if original.id != nil {
					Button("Delete Profile", role: .destructive) { deleting = true }.disabled(uncertain)
				}
			}
			.navigationTitle("Release Profile")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			.disabled(busy).interactiveDismissDisabled(busy)
			.confirmationDialog("Save on \(server)?", isPresented: $reviewing, titleVisibility: .visible) {
				Button("Save Profile") { Task { await change(false) } }
			} message: {
				Text(draft.tags.isEmpty ? "Applies to all series in the indexer scope." : "Applies to matching tagged series.")
			}
			.confirmationDialog("Delete on \(server)?", isPresented: $deleting, titleVisibility: .visible) {
				Button("Delete Profile", role: .destructive) { Task { await change(true) } }
			} message: {
				Text(original.enabled ? "Previously excluded releases may become eligible." : "Remove this disabled profile.")
			}
		}
	}
	private func terms(_ title: String, _ key: String, _ items: Binding<[String]>) -> some View {
		Section(title) {
			ForEach(items.wrappedValue.indices, id: \.self) { index in
				HStack {
					TextField(
						"Term",
						text: Binding(
							get: {
								items.wrappedValue.indices.contains(index) ? items.wrappedValue[index] : ""
							}, set: { value in if items.wrappedValue.indices.contains(index) { items.wrappedValue[index] = value } })
					)
					.autocorrectionDisabled()
					#if os(iOS) || os(visionOS)
						.textInputAutocapitalization(.never)
					#endif
					Button("Remove", systemImage: "minus.circle") { items.wrappedValue.remove(at: index) }.labelStyle(.iconOnly)
						.buttonStyle(.plain)
				}
			}
			Button("Add Term") { items.wrappedValue.append("") }
			if let problem = errors[key] { Text(problem).foregroundStyle(.red) }
		}
	}
	private func change(_ delete: Bool) async {
		guard !busy, !uncertain else { return }
		busy = true
		errors = [:]
		defer { busy = false }
		do {
			try await client.changePolicy(draft, original: original, delete: delete)
			dismiss()
		} catch Failure.validation(let issues) {
			for issue in issues {
				errors[issue.propertyName.lowercased()] = HistoryEvent.safe(issue.errorMessage ?? "Invalid value")
			}
			message = "Sonarr rejected the profile. Check the rules."
		} catch { uncertain = true; message = "Change not verified. Close and check the refreshed profiles." }
	}
}
