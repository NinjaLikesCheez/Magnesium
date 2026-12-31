import CommonArrUI
import SonarrAPI
import SwiftUI

struct ProviderFields: View {
	let client: Client
	let type: ProviderType
	@Binding var draft: Provider
	@State private var advanced = false
	@State private var originals: [String: Wire] = [:]
	@State private var edits: [String: ProviderSecret] = [:]
	@State private var authorizing = false
	@Environment(\.openURL) private var openURL
	var body: some View {
		Section("Configuration") {
			Toggle("Advanced", isOn: $advanced)
			ForEach(draft.fields, id: \.fieldName) { field in
				if visible(field) {
					ProviderInput(client: client, type: type, field: field, draft: $draft, secret: secret(field.fieldName))
				}
			}
		}
		if draft.fields.contains(where: { $0["type"].string.lowercased() == "oauth" }) {
			Button("Authorize in Sonarr") { authorizing = true }
				.confirmationDialog("Open this server’s web interface?", isPresented: $authorizing, titleVisibility: .visible) {
					Button("Open Sonarr") { openURL(client.providerSettingsURL(type)) }
				} message: {
					Text(
						"Authorize on this server, then reopen the editor. Unsaved changes are not transferred."
					)
				}
		}
	}
	private func secret(_ key: String) -> Binding<ProviderSecret> {
		Binding(get: { edits[key] ?? .unchanged }, set: { edit in
			let original = originals[key] ?? draft.value(key)
			originals[key] = original
			edits[key] = edit
			draft.editSecret(key, original: original, edit: edit)
		})
	}

	private func visible(_ field: Wire) -> Bool {
		if field["advanced"].enabled && !advanced { return false }
		switch field["hidden"].string.lowercased() {
		case "hidden": return false
		case "hiddenifnotset":
			return edits[field.fieldName] != nil || !field["value"].string.isEmpty || !field["value"].items.isEmpty
		case "", "visible": return true
		default: return false
		}
	}
}

extension Provider {
	mutating func editSecret(_ key: String, original: Wire, edit: ProviderSecret) {
		switch edit {
		case .unchanged: set(key, original)
		case .replace(let value): set(key, .text(value))
		case .clear: set(key, .text(""))
		}
	}
}

extension Wire {
	var fieldName: String { self["name"].string }
	var labelText: String {
		let label = self["label"].string
		return label.isEmpty ? fieldName : label
	}
}

@Observable @MainActor final class FieldOptions {
	var choices: [Wire]?
	var loading = false
	var failed = false
	private var ticket = UUID()
	func reset() { ticket = UUID(); choices = nil; loading = false; failed = false }
	func load(_ get: () async throws -> [Wire]) async {
		reset()
		let id = ticket
		loading = true
		defer { if id == ticket { loading = false } }
		do {
			let result = try await get()
			if id == ticket && !Task.isCancelled { choices = result }
		} catch { if id == ticket && !Task.isCancelled { failed = true } }
	}
}

private struct ProviderInput: View {
	let client: Client
	let type: ProviderType
	let field: Wire
	@Binding var draft: Provider
	@State private var options = FieldOptions()
	@State private var folder = false
	@Binding var secret: ProviderSecret
	private var key: String { field.fieldName }
	private var title: String { field.labelText }
	private var kind: String { field["type"].string.lowercased() }
	private var action: String { field["selectOptionsProviderAction"].string }
	private var value: Binding<Wire> { Binding(get: { draft.value(key) }, set: { draft.set(key, $0) }) }
	private var text: Binding<String> {
		Binding(get: { value.wrappedValue.string }, set: { value.wrappedValue = .text($0) })
	}
	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			if !field["section"].string.isEmpty { Text(field["section"].string).font(.caption) }
			if Provider.isHeaderField(field) {
				Text(title + " · Edit in Sonarr").foregroundStyle(.secondary)
			} else if Provider.sensitive(field) || secret != .unchanged {
				if kind != "oauth" {
					ProviderSecretInput(title, stored: draft.serverID != nil, edit: $secret)
				}
			} else {
				control
			}
			if !field["unit"].string.isEmpty { Text(field["unit"].string).font(.caption) }
			if !field["helpText"].string.isEmpty { Text(HistoryEvent.safe(field["helpText"].string)).font(.footnote) }
			if !field["helpTextWarning"].string.isEmpty {
				Text(HistoryEvent.safe(field["helpTextWarning"].string)).font(.footnote).foregroundStyle(.orange)
			}
		}
		.autocorrectionDisabled()
		#if os(iOS) || os(visionOS)
			.textInputAutocapitalization(.never)
		#endif
		.onChange(of: draft.resource) { options.reset() }
	}
	@ViewBuilder private var control: some View {
		switch kind {
		case "checkbox":
			Toggle(title, isOn: Binding(get: { value.wrappedValue.enabled }, set: { value.wrappedValue = .flag($0) }))
		case "number":
			Text(title).font(.caption)
			TextField(
				title,
				value: Binding(
					get: { Double(text.wrappedValue) },
					set: { amount in
						if let amount { value.wrappedValue = .number(Decimal(amount)) }
					}), format: .number)
		case "select", "tagselect", "device":
			select
		case "tag":
			Text(title).font(.caption)
			TextField(
				title,
				text: Binding(
					get: { value.wrappedValue.items.map(\.string).joined(separator: ",") },
					set: {
						value.wrappedValue = .list($0.split(separator: ",").map { .text(String($0)) })
					}))
		case "textbox", "url", "filepath", "path":
			ProviderTextInput(title, placeholder: field["placeholder"].string, text: text)
			if kind == "path" {
				Button("Browse") { folder = true }
					.sheet(isPresented: $folder) { FolderPicker(client: client) { text.wrappedValue = $0 } }
			}
		case "oauth": EmptyView()
		default: Text(title + " · Edit in Sonarr").foregroundStyle(.secondary)
		}
	}
	@ViewBuilder private var select: some View {
		let choices = options.choices ?? field["selectOptions"].items
		if !action.isEmpty {
			Button("Load " + title) {
				Task { await options.load { try await client.providerOptions(draft, type: type, action: action) } }
			}
			.disabled(options.loading)
			if options.failed { Text("Options unavailable. Check the configuration.") }
		}
		let selected = value.wrappedValue
		let indices = choices.indices.filter {
			choices[$0]["value"] == selected || selected.items.contains(choices[$0]["value"])
		}
		ProviderChoices(title, labels: choices.map { $0["name"].string }, selected: Set(indices)) { index in
			let option = choices[index]["value"]
			if case .list(let items) = value.wrappedValue {
				value.wrappedValue = .list(items.contains(option) ? items.filter { $0 != option } : items + [option])
			} else {
				value.wrappedValue = option
			}
		}
	}
}
