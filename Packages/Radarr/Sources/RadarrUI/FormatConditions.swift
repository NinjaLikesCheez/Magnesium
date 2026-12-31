import RadarrAPI
import SwiftUI

struct FormatConditions: View {
	@Binding var draft: CustomFormat
	let catalog: FormatCatalog

	var body: some View {
		ForEach(draft.specifications.indices, id: \.self) { index in
			let condition = draft.specifications[index]
			let binding = $draft.specifications[index]
			Section(condition.title) {
				TextField("Condition name", text: binding.name)
				Toggle("Required", isOn: binding.required)
				Toggle("Negate", isOn: binding.negate)
				if let template = catalog.schema.first(where: { $0.implementation == condition.implementation }) {
					ForEach(condition.fields.indices, id: \.self) { position in
						if let schema = template.fields.first(where: { $0.key == condition.fields[position].key }) {
							FormatField(schema: schema, field: binding.fields[position])
						}
					}
				}
				if !catalog.supports(condition) {
					Text("Missing name or unsupported condition. Saving is disabled.")
				}
				Button("Remove Condition", role: .destructive) { draft.specifications.remove(at: index) }
			}
		}
		Section {
			Menu("Add Condition") {
				ForEach(catalog.schema, id: \.implementation) { template in
					Button(template.title) { draft.specifications.append(template.formatTemplate) }
				}
			}
			if draft.specifications.isEmpty { Text("Add at least one condition.") }
		}
	}
}

private struct FormatField: View {
	let schema: TagField
	@Binding var field: TagField

	@ViewBuilder var body: some View {
		switch (schema.kind, field.value) {
		case ("textbox", .text), ("textbox", nil), ("textbox", .null):
			TextField(schema.title, text: Binding(get: {
				if case .text(let text) = field.value { return text }
				return ""
			}, set: { field.value = .text($0) })).autocorrectionDisabled()
		case ("number", .integer), ("number", nil), ("number", .null):
			TextField(schema.title, value: $field.integer, format: .number.grouping(.never))
		case ("checkbox", .flag(let enabled)):
			Toggle(schema.title, isOn: Binding(get: { enabled }, set: { field.value = .flag($0) }))
		case ("select", .integer(let value)) where schema.options[value] != nil:
			Picker(schema.title, selection: $field.integer) {
				ForEach(schema.options.keys.sorted(), id: \.self) { key in
					Text(schema.options[key] ?? "").tag(key)
				}
			}
		default:
			LabeledContent(schema.title, value: "Unsupported • Kept unchanged")
		}
	}
}
