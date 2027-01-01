import RadarrAPI
import SwiftUI

@MainActor struct ReleasePolicyFields {
	let model: ReleasePolicies.Model
	let editID: UUID
	let structure: UUID
	let draft: ReleasePolicy

	var live: ReleasePolicy {
		guard model.editID == editID, model.structure == structure else { return draft }
		return model.draft ?? draft
	}

	func update(_ change: (inout ReleasePolicy) -> Void) {
		model.update(self, structural: false, change)
	}

	func restructure(_ change: (inout ReleasePolicy) -> Void) {
		model.update(self, structural: true, change)
	}

	func text(_ key: String) -> Binding<String> {
		Binding(get: { live[text: key] }, set: { value in update { $0[text: key] = value } })
	}

	func integer(_ key: String) -> Binding<Int> {
		Binding(get: { live[int: key] }, set: { value in update { $0[int: key] = value } })
	}

	func flag(_ key: String) -> Binding<Bool> {
		Binding(get: { live[flag: key] }, set: { value in update { $0[flag: key] = value } })
	}
}

struct ReleasePolicyNumber: View {
	let title: String
	@Binding private var value: Int
	@State private var input: String

	init(_ title: String, value: Binding<Int>) {
		self.title = title
		_value = value
		_input = State(initialValue: String(value.wrappedValue))
	}

	var body: some View {
		LabeledContent(title) {
			TextField(title, text: Binding(get: { input }, set: { text in
				input = text
				// Invalid text must block review, not silently submit the previous value.
				value = Int(text) ?? Int.max
			})).multilineTextAlignment(.trailing)
		}
		if Int32(input) == nil { Text("Enter a whole number for \(title).").foregroundStyle(.secondary) }
	}
}

struct ReleasePolicyTags: View {
	let fields: ReleasePolicyFields
	let catalog: ReleasePolicyCatalog

	var body: some View {
		Section("Movie Tags") {
			Text(catalog.kind == .terms ? "No tags means all movies. Otherwise any matching tag applies."
				: "Select one or more tags not used by another delay profile.")
			ForEach(catalog.tags) { tag in
				Toggle(tag.label, isOn: Binding(get: { fields.live.tags.contains(tag.id) }, set: { included in
					fields.update { draft in
						if included { draft.tags.insert(tag.id) } else { draft.tags.remove(tag.id) }
					}
				}))
			}
			ForEach(fields.draft.tags.subtracting(catalog.tags.map(\.id)).sorted(), id: \.self) { id in
				Button("Remove missing tag \(id)") { fields.update { $0.tags.remove(id) } }
			}
		}
	}
}
