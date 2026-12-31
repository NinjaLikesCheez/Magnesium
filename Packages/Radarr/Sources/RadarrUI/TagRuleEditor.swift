import RadarrAPI
import SwiftUI

struct TagRuleEditor: View {
	@Binding var rule: TagRule
	let snapshot: TagManager.Snapshot

	var body: some View {
		Section {
			TextField("Rule name", text: $rule.name)
			Toggle("Remove tags when conditions no longer match", isOn: $rule.removeTagsAutomatically)
		} footer: {
			Text("Saving changes the rule on Radarr. It does not request an immediate run on existing movies.")
		}
		Section("Tags to assign") {
			ForEach(snapshot.tags) { tag in
				Toggle(tag.label, isOn: Binding(get: { rule.tags.contains(tag.id) }, set: { selected in
					if selected { rule.tags.insert(tag.id) } else { rule.tags.remove(tag.id) }
				}))
			}
			ForEach(rule.tags.subtracting(snapshot.tags.map(\.id)).sorted(), id: \.self) { id in
				Button("Remove missing tag ID \(id)") { rule.tags.remove(id) }
			}
		}
		ForEach(rule.specifications.indices, id: \.self) { index in
			condition($rule.specifications[index], at: index)
		}
		Section {
			Menu("Add Condition", systemImage: "plus") {
				ForEach(snapshot.schema.indices, id: \.self) { index in
					let option = snapshot.schema[index]
					Button(option.title) { rule.specifications.append(option.template) }
						.disabled(!supported(option))
				}
			}
			.disabled(snapshot.schema.isEmpty)
		} footer: {
			Text("Choose at least one tag and one condition. Unsupported conditions are preserved.")
		}
	}

	private func supported(_ item: TagCondition) -> Bool {
		!item.implementation.isEmpty && snapshot.schema.contains { $0.implementation == item.implementation }
			&& item.fields.allSatisfy(\.supported)
	}

	private func condition(_ binding: Binding<TagCondition>, at index: Int) -> some View {
		Section(binding.wrappedValue.title) {
			if supported(binding.wrappedValue) {
				TextField("Condition name", text: binding.name)
				Toggle("Required", isOn: binding.required)
				Toggle("Negate", isOn: binding.negate)
				ForEach(binding.wrappedValue.fields.indices, id: \.self) { field in
					TagFieldControl(field: binding.fields[field], tags: snapshot.tags)
				}
				Button("Remove Condition", role: .destructive) { rule.specifications.remove(at: index) }
			} else {
				Text(binding.wrappedValue.name)
				Text("Unsupported condition. It will be saved unchanged.").foregroundStyle(.secondary)
			}
		}
	}
}

private struct TagFieldControl: View {
	@Binding var field: TagField
	let tags: [MovieAddChoices.Tag]

	var body: some View {
		switch field.kind {
		case "number": TextField(field.title, value: $field.integer, format: .number.grouping(.never))
		case "movietag":
			Picker(field.title, selection: $field.integer) {
				if !tags.contains(where: { $0.id == field.integer }) {
					Text(field.integer == 0 ? "Choose a tag" : "Missing tag ID \(field.integer)").tag(field.integer)
				}
				ForEach(tags) { tag in Text(tag.label).tag(tag.id) }
			}
		case "select":
			Picker(field.title, selection: $field.integer) {
				ForEach(field.options.keys.sorted(), id: \.self) { id in Text(field.options[id] ?? "").tag(id) }
			}
		case "tag":
			ForEach(field.terms.indices, id: \.self) { index in
				HStack {
					TextField("\(field.title) \(index + 1)", text: Binding(
						get: { field.terms.indices.contains(index) ? field.terms[index] : "" },
						set: { if field.terms.indices.contains(index) { field.terms[index] = $0 } }
					))
					Button("Remove term \(index + 1)", systemImage: "minus.circle", role: .destructive) {
						field.terms.remove(at: index)
					}
					.labelStyle(.iconOnly)
					.buttonStyle(.plain)
				}
			}
			Button("Add term for \(field.title)", systemImage: "plus") { field.terms.append("") }
		default: Text("Unsupported field")
		}
	}
}
