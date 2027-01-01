import CommonArrUI
import RadarrAPI
import SwiftUI

extension ProviderManagement.Editor {
	@ViewBuilder var bulkControls: some View {
		Section("Select Providers") {
			if checks.rows.isEmpty { Text("No providers configured") }
			ForEach(checks.rows, id: \.id) { row in
				Toggle(row.name, isOn: Binding(get: { model.bulk.ids.contains(row.id) }, set: { selected in
					if selected { model.bulk.ids.insert(row.id) } else { model.bulk.ids.remove(row.id) }
				})).privacySensitive()
			}
		}
		Section("Changes") {
			ForEach(kind.switches, id: \.self) { key in
				let supported = model.selected.allSatisfy { $0.supports(key, kind: kind) }
				if supported || model.bulk.changes[key] != nil {
					Picker(label(key), selection: Binding(get: { flag(key) }, set: { value in
						model.bulk.changes[key] = value.map(FilterValue.flag)
					})) {
						Text("Unchanged").tag(nil as Bool?)
						Text("On").tag(Optional(true))
						Text("Off").tag(Optional(false))
					}
				}
				if !supported { Text("\(label(key)) isn’t supported by every selection. Leave it unchanged.") }
			}
			Toggle("Change priority", isOn: include("priority", initial: .integer(1)))
			if let value = model.bulk.changes["priority"] { priority(value) { model.bulk.changes["priority"] = $0 } }
			Toggle("Replace tags", isOn: include("tags", initial: .list([])))
			if let value = model.bulk.changes["tags"] {
				tags(value) { model.bulk.changes["tags"] = $0 }
				Text("An empty selection clears all tags on the selected providers.")
			}
			policy
			reviewButton(.bulk)
		}
		Section {
			reviewButton(.bulkRemove)
		} footer: {
			if !model.bulk.changes.isEmpty { Text("Leave all settings unchanged to remove providers.") }
		}
	}

	private func include(_ key: String, initial: FilterValue) -> Binding<Bool> {
		Binding(get: { model.bulk.changes[key] != nil }, set: { model.bulk.changes[key] = $0 ? initial : nil })
	}

	private func flag(_ key: String) -> Bool? {
		if case .flag(let value) = model.bulk.changes[key] { return value }
		return nil
	}

	@ViewBuilder var globals: some View {
		Section("All \(kind.title)") {
			if let config = model.config {
				if kind == .indexer {
					ForEach(["rssSyncInterval", "minimumAge", "retention", "maximumSize"], id: \.self) { key in
						if let value = config.values[key] {
							ProviderTextInput(label(key), text: Binding(get: { value.string }, set: { input in
								model.config?.values[key] = Int(input).map(FilterValue.integer) ?? .text(input)
							}))
						}
					}
					Text("Set RSS to 10–120 minutes or 0 to disable scheduled sync. Other limits cannot be negative.")
				} else {
					ForEach(["enableCompletedDownloadHandling", "autoRedownloadFailed",
						"autoRedownloadFailedFromInteractiveSearch"], id: \.self) { key in
						Toggle(label(key), isOn: Binding(get: { config.values[key] == .flag(true) }, set: {
							model.config?.values[key] = .flag($0)
						}))
					}
					Text("Completed handling imports finished downloads. Removal is set per client.")
					Text("Retrying failures can start replacement downloads, including interactive grabs when enabled.")
				}
				reviewButton(.globals)
			} else {
				Text("Global settings unavailable. Refresh to try again.")
			}
		}
	}

	@ViewBuilder func summary(_ review: ProviderManagement.Review) -> some View {
		Section("Review: \(review.action.title)") {
			Text(verbatim: name).font(.headline).privacySensitive()
			Text(review.action.warning(kind))
			switch review.action {
			case .bulk, .bulkRemove:
				ForEach(review.targets, id: \.id) { row in
					LabeledContent("#\(row.id)", value: row.name).privacySensitive()
				}
				if review.action == .bulk {
					values(review.bulk.changes)
					policy
				}
			case .globals:
				if let config = review.config {
					values(config.values.filter { model.originalConfig?.values[$0.key] != $0.value })
				}
			case .sync: EmptyView()
			case .remove, .save, .test:
				if let item = review.item {
					Text(verbatim: item.name).privacySensitive()
					Text(verbatim: item["implementation"].string)
					if review.action != .remove { itemSummary(item) }
				}
			}
			let destructive = review.action == .remove || review.action == .bulkRemove
			Button(review.action.title, role: destructive ? .destructive : nil) {
				Task { await model.confirm() }
			}.disabled(!model.allowed(review.action))
			Button("Cancel", role: .cancel) { model.cancel() }
		}
	}

	@ViewBuilder private func itemSummary(_ item: ProviderResource) -> some View {
		let keys = kind.switches.filter { item.supports($0, kind: kind) } + ["tags"]
		values(Dictionary(uniqueKeysWithValues: keys.map { ($0, item[$0]) }))
		if kind != .notification { LabeledContent("Priority", value: item["priority"].string) }
		ForEach(item.fields.indices, id: \.self) { index in
			let row = item.fields[index]
			let field = ProviderField(row: row, selection: checks.selection)
			if let original = checks.original, original.fields.indices.contains(index),
				!original.fields[index].matchesProviderValue(row) {
				LabeledContent(field.title, value: checks.edits[field.name] == .clear ? "Clear" : "Changed")
			}
		}
		policy
	}

	private func values(_ settings: [String: FilterValue]) -> some View {
		ForEach(settings.keys.sorted(), id: \.self) { key in
			let value = settings[key] ?? .null
			if key == "tags" {
				let labels = model.tags.filter { value.items.contains(.integer($0.id)) }.map(\.label)
				LabeledContent("Tags", value: value.items.isEmpty ? "None" : labels.joined(separator: ", ")).privacySensitive()
			} else if case .flag(let enabled) = value {
				LabeledContent(label(key), value: enabled ? "On" : "Off")
			} else if case .integer(let number) = value {
				LabeledContent(label(key), value: String(number))
			}
		}
	}
}
