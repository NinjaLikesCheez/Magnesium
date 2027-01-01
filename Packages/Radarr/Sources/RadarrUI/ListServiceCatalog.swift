import RadarrAPI
import SwiftUI

struct ListServiceCatalog: View {
	@State private var model: ListAndMetadata.Model
	let kind: ListService
	@State private var rows: [ProviderResource] = []
	@State private var templates: [ProviderResource] = []
	@State private var loaded = false
	@State private var editing: ProviderResource?
	@State private var editorID = UUID()
	@State private var selected = Set<Int>()
	@State private var changes: [String: FilterValue] = [:]
	@State private var reviewing = false

	init(session: RadarrSession, kind: ListService) {
		_model = State(initialValue: ListAndMetadata.Model(session: session))
		self.kind = kind
	}

	var body: some View {
		Form {
			ListServiceStatus(model: model, refresh: load)
			if let editing {
				ListServiceEditor(model: model, kind: kind, original: editing) { saved in
					self.editing = nil
					model.message = nil
					if saved {
						await load()
						model.message = "Change confirmed. Masked credentials cannot be verified by reading them back."
					}
				}.id(editorID)
			} else if loaded {
				Group {
					if reviewing { review } else { catalog }
				}.disabled(!model.ready)
			}
		}
		.navigationTitle(kind == .metadata ? "Metadata Consumers" : "Import Lists")
		.task {
			model.appear(); await load()
		}
		.onDisappear { model.leave() }
	}

	@ViewBuilder private var catalog: some View {
		Section("Configured") {
			if rows.isEmpty { Text("None configured") }
			ForEach(rows, id: \.id) { row in
				Button {
					begin(row)
				} label: {
					let active = row[kind == .metadata ? "enable" : "enabled"] == .flag(true)
					LabeledContent(row.name, value: active ? "Enabled" : "Disabled").privacySensitive()
				}
			}
		}
		Section(kind == .metadata ? "Add Consumer" : "Add List") {
			if templates.isEmpty { Text("Radarr supplied no supported templates. Existing entries are still available.") }
			ForEach(templates.indices, id: \.self) { index in
				let row = templates[index]
				Button(
					row["implementationName"].string.isEmpty ? row["implementation"].string : row["implementationName"].string
				) {
					begin(row)
				}
			}
		}
		if kind == .importlist && !rows.isEmpty { bulk }
	}

	private var targets: [ProviderResource] { rows.filter { selected.contains($0.id) } }

	private var bulk: some View {
		Section("Bulk Edit") {
			ForEach(rows, id: \.id) { row in
				Toggle(
					row.name,
					isOn: Binding(
						get: { selected.contains(row.id) },
						set: { include in
							if include { selected.insert(row.id) } else { selected.remove(row.id) }
						})
				).privacySensitive()
			}
			ForEach(["enabled", "enableAuto"], id: \.self) { key in
				let title: String = key == "enabled" ? "Enabled" : "Automatic additions"
				Picker(title, selection: bulkFlag(key)) {
					Text("Unchanged").tag(0)
					Text("On").tag(1)
					Text("Off").tag(2)
				}
			}
			Picker(
				"Minimum availability",
				selection: Binding(
					get: { changes["minimumAvailability"]?.string ?? "" },
					set: { changes["minimumAvailability"] = $0.isEmpty ? nil : .text($0) })
			) {
				Text("Unchanged").tag("")
				ForEach(MovieAvailability.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
			}
			Button("Review Changes") { reviewing = true }.disabled(selected.isEmpty || changes.isEmpty)
		}
	}

	private func bulkFlag(_ key: String) -> Binding<Int> {
		Binding<Int>(
			get: {
				guard let value = changes[key] else { return 0 }
				return value == .flag(true) ? 1 : 2
			},
			set: { selection in
				changes[key] = selection == 0 ? nil : .flag(selection == 1)
			})
	}

	private var review: some View {
		Section("Review Bulk Edit") {
			ForEach(targets, id: \.id) { row in Text(verbatim: row.name).privacySensitive() }
			ForEach(changes.keys.sorted(), id: \.self) { key in
				let value = changes[key] ?? .null
				LabeledContent(key, value: value.string.isEmpty ? (value == .flag(true) ? "On" : "Off") : value.string)
			}
			Text("Future syncs may add movies and start searches. Check library cleaning before disabling lists.")
			Button("Apply to \(targets.count) Lists") { Task { await apply() } }
			Button("Cancel", role: .cancel) { reviewing = false }
		}
	}

	private func apply() async {
		let expected = selected
		guard reviewing,
			let confirmed = await model.run(
				writing: true,
				{ [targets, changes] in
					try await $0.editLists(targets, changes: changes)
				})
		else { return }
		let missing = expected.subtracting(confirmed).sorted()
		await load()
		model.message =
			missing.isEmpty
			? "Changes confirmed for \(confirmed.count) lists."
			: "Unconfirmed list IDs: " + missing.map(String.init).joined(separator: ", ")
	}

	private func begin(_ item: ProviderResource) {
		model.message = nil
		editorID = UUID()
		editing = item
	}

	private func load() async {
		guard
			let result = await model.run({ [kind] client in
				let rows = try await client.services(kind)
				let templates = try? await client.services(kind, templates: true)
				return (rows, templates ?? [])
			})
		else { return }
		(rows, templates) = result
		loaded = true
		editing = nil
		selected = []
		changes = [:]
		reviewing = false
	}
}
