import RadarrAPI
import SwiftUI

struct FormatConditions: View {
	@Binding var draft: CustomFormat
	let catalog: FormatCatalog

	func binding(for condition: TagCondition) -> Binding<TagCondition> {
		Binding(get: {
			draft.specifications.first { $0.editorID == condition.editorID } ?? condition
		}, set: { updated in
			guard let index = draft.specifications.firstIndex(where: { $0.editorID == condition.editorID }) else { return }
			draft.specifications[index] = updated
		})
	}

	var body: some View {
		ForEach(draft.specifications, id: \.editorID) { condition in
			let binding = self.binding(for: condition)
			let template = catalog.schema.first { $0.implementation == condition.implementation }
			Section(template?.title ?? "Unsupported condition") {
				TextField("Condition name", text: binding.name)
				Toggle("Required", isOn: binding.required)
				Toggle("Negate", isOn: binding.negate)
				if let template {
					ForEach(template.fields, id: \.key) { schema in
						if let field = condition.fields.first(where: { $0.key == schema.key }) {
							FormatField(schema: schema, field: Binding(get: {
								binding.wrappedValue.fields.first { $0.key == field.key } ?? field
							}, set: { updated in
								var value = binding.wrappedValue
								guard let index = value.fields.firstIndex(where: { $0.key == field.key }) else { return }
								value.fields[index] = updated
								binding.wrappedValue = value
							}))
						}
					}
				}
				if !catalog.supports(condition) {
					Text("Missing name or unsupported condition. Saving is disabled.")
				}
				Button("Remove Condition", role: .destructive) {
					draft.specifications.removeAll { $0.editorID == condition.editorID }
				}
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
