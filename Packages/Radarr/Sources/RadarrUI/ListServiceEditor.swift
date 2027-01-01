import CommonArrUI
import RadarrAPI
import SwiftUI

struct ListServiceEditor: View {
	let model: ListAndMetadata.Model
	let kind: ListService
	let original: ProviderResource
	let finish: (Bool) async -> Void
	@State private var draft: ProviderResource
	@State private var options: ListServiceOptions?
	@State private var selection = UUID()
	@State private var secrets: [String: ProviderSecret] = [:]
	@State private var removing = false
	@State private var saving = false

	init(
		model: ListAndMetadata.Model, kind: ListService, original: ProviderResource, finish: @escaping (Bool) async -> Void
	) {
		self.model = model
		self.kind = kind
		self.original = original
		self.finish = finish
		var copy = original
		if copy["tags"] == .null { copy["tags"] = .list([]) }
		_draft = State(initialValue: copy)
	}

	private var destination: ListServiceDestination? { options?.destination(draft) }
	private var fields: [ProviderField] { original.fields.map { ProviderField(row: $0, selection: selection) } }
	private var valid: Bool {
		guard draft.name.contains(where: { !$0.isWhitespace }), kind == .metadata || destination != nil,
			draft.fields.allSatisfy({ ProviderField(row: $0, selection: selection).valid }),
			!secrets.values.contains(.replace("********")) else { return false }
		return original.allowsServiceDraft(draft)
	}

	var body: some View {
		Group {
			Section {
				LabeledContent("Implementation", value: original["implementation"].string)
				ProviderTextInput("Name", text: text("name"))
					.task {
						if kind == .importlist, options == nil { options = await model.run { try await $0.listOptions() } }
					}
					.onChange(of: draft) { model.message = nil }
				Toggle("Enabled", isOn: flag(kind == .metadata ? "enable" : "enabled"))
			} footer: {
				if kind == .metadata {
					Text("Future imports may write metadata and artwork. Saving does not request a library rewrite.")
				} else {
					Text("Enabled lists contribute to future syncs and library cleaning. Changes may trigger additions and searches.")
				}
			}
			if kind == .importlist, let options { listOptions(options) }
			Section(kind == .metadata ? "Files and Artwork" : "Provider Settings") {
				if fields.isEmpty { Text("No additional options supplied by Radarr.") }
				ForEach(fields.filter(\.shown), id: \.name) { field in input(field) }
			}
			Section {
				if !valid {
					Text("Check required fields. Replace saved credentials or edit read-only settings in Radarr.")
				}
				Button("Test Without Saving") { Task { await submit(test: true) } }.disabled(!valid)
				saveButton.disabled(!valid || (original.id != 0 && draft == original))
				if original.id != 0 { removeButton }
				Button("Discard and Return", role: .cancel) { Task { await finish(false) } }
			} footer: { Text("Tests and saves can contact the provider.") }
		}
		.disabled(!model.ready)
		.privacySensitive()
	}

	private var saveButton: some View {
		Button("Review Save") { saving = true }
		.confirmationDialog("Save \(draft.name)?", isPresented: $saving, titleVisibility: .visible) {
			Button("Save") { Task { await submit(test: false) } }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text(kind == .metadata ? "Changes future file and artwork writes." : "This changes future imports and searches.")
		}
	}

	private var removeButton: some View {
		Button("Remove", role: .destructive) { removing = true }
		.confirmationDialog("Remove \(original.name)?", isPresented: $removing, titleVisibility: .visible) {
			Button("Remove", role: .destructive) { Task { await remove() } }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text(kind == .metadata ? "This stops future writes by this consumer."
				: "Check library cleaning first. The next sync may remove movies or delete files absent from other lists.")
		}
	}

	private func listOptions(_ options: ListServiceOptions) -> some View {
		Section("Imports") {
			Toggle("Automatically Add Movies", isOn: flag("enableAuto"))
			Picker("Root folder", selection: text("rootFolderPath")) {
				Text("Choose a folder").tag("")
				ForEach(options.roots.filter(\.accessible)) { Text(verbatim: $0.path).tag($0.path) }
			}
			Picker("Quality profile", selection: Binding(get: { Int(draft["qualityProfileId"].string) ?? 0 },
				set: { draft["qualityProfileId"] = .integer($0) })) {
				Text("Choose a profile").tag(0)
				ForEach(options.choices.profiles) { Text(verbatim: $0.name).tag($0.id) }
			}
			Picker("Availability", selection: text("minimumAvailability")) {
				ForEach(MovieAvailability.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
			}
			Picker("Monitor", selection: text("monitor")) {
				ForEach(MovieMonitor.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
			}
			Toggle("Search on Add", isOn: flag("searchOnAdd")).disabled(draft["monitor"] == .text("none"))
			ForEach(options.choices.tags) { tag in
				Toggle(tag.label, isOn: Binding(get: { draft["tags"].items.contains(.integer(tag.id)) }, set: { include in
					var tags = draft["tags"].items.filter { $0 != .integer(tag.id) }
					if include { tags.append(.integer(tag.id)) }
					draft["tags"] = .list(tags)
				}))
			}
		}
	}

	private func text(_ key: String) -> Binding<String> {
		Binding(get: { draft[key].string }, set: { draft[key] = .text($0) })
	}

	private func flag(_ key: String) -> Binding<Bool> {
		Binding(get: { draft[key] == .flag(true) }, set: { draft[key] = .flag($0) })
	}

	private func value(_ field: ProviderField) -> FilterValue {
		draft.fields.first { $0["name"] == .text(field.name) }?["value"] ?? .null
	}

	@ViewBuilder private func input(_ field: ProviderField) -> some View {
		let current = value(field)
		if !field.supported || field.dynamicCategories {
			Text("\(field.title) · Configure in Radarr").foregroundStyle(.secondary)
		} else if field.sensitive || field.kind == "url" {
			ProviderSecretInput(field.title, stored: field.populated, edit: Binding(get: {
				secrets[field.name] ?? .unchanged
			}, set: { edit in
				secrets[field.name] = edit == .unchanged ? nil : edit
				draft.set(field.name, edit == .unchanged ? field.value : .text(edit.input))
			}))
		} else if field.kind == "checkbox" {
			Toggle(field.title, isOn: Binding(get: { current == .flag(true) }, set: { draft.set(field.name, .flag($0)) }))
		} else if field.isChoice {
			let rows = field.row["selectOptions"].items
			let selected = rows.indices.filter { current == rows[$0]["value"] || current.items.contains(rows[$0]["value"]) }
			ProviderChoices(field.title, labels: rows.map { $0["name"].string }, selected: Set(selected)) { index in
				let choice = rows[index]["value"]
				if case .list(var items) = value(field) {
					if items.contains(choice) { items.removeAll { $0 == choice } } else { items.append(choice) }
					draft.set(field.name, .list(items))
				} else { draft.set(field.name, choice) }
			}
		} else {
			ProviderTextInput(field.title, text: Binding(get: {
				field.kind == "tag" ? current.items.map(\.string).joined(separator: ",") : current.string
			}, set: { text in
				if field.kind == "tag" {
					draft.set(field.name, .list(text.split(separator: ",").map { .text(String($0)) }))
				} else if field.kind == "number", let number = Int(text) {
					draft.set(field.name, .integer(number))
				} else { draft.set(field.name, .text(text)) }
			}))
		}
	}

	private func submit(test: Bool) async {
		guard valid, await model.run(writing: true, { [kind, original, draft, destination] client in
			if test {
				try await client.testService(kind, original: original, draft: draft, destination: destination)
			} else {
				try await client.saveService(kind, original: original, draft: draft, destination: destination)
			}
		}) != nil else { return }
		if test { model.message = "Test passed. Nothing saved." } else { await finish(true) }
	}

	private func remove() async {
		guard await model.run(writing: true, { [kind, original] in
			try await $0.removeService(kind, original: original)
		}) != nil else { return }
		await finish(true)
	}
}
