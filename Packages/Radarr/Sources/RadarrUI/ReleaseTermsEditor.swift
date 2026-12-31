import RadarrAPI
import SwiftUI

extension ReleasePolicyFields {
	func term(_ key: String, at index: Int) -> Binding<String> {
		Binding(get: {
			let values = live[terms: key]
			return values.indices.contains(index) ? values[index] : ""
		}, set: { value in
			update { policy in
				guard policy[terms: key].indices.contains(index) else { return }
				policy[terms: key][index] = value
			}
		})
	}

	func removeTerm(_ key: String, at index: Int) {
		guard draft[terms: key].indices.contains(index) else { return }
		restructure { $0[terms: key].remove(at: index) }
	}

	func appendTerm(_ key: String) {
		restructure { $0[terms: key].append("") }
	}
}

struct ReleaseTermsEditor: View {
	let fields: ReleasePolicyFields
	let catalog: ReleasePolicyCatalog

	var body: some View {
		Section("Release Terms") {
			TextField("Name", text: fields.text("name"))
			Toggle("Enabled", isOn: fields.flag("enabled"))
			Picker("Indexer", selection: fields.integer("indexerId")) {
				Text("All Indexers").tag(0)
				let selected = fields.draft[int: "indexerId"]
				if selected != 0 && !catalog.choices.contains(where: { $0.id == selected }) {
					Text("Unavailable Indexer").tag(selected)
				}
				ForEach(catalog.choices) { choice in Text(choice.name).tag(choice.id) }
			}
			Text("Enter one term per field. Plain text ignores case. Use /expression/i for a pattern. Scores won’t change.")
		}
		terms("required", title: "Must Contain Any")
		terms("ignored", title: "Reject If Any Match")
	}

	private func terms(_ key: String, title: String) -> some View {
		Section(title) {
			ForEach(fields.draft[terms: key].indices, id: \.self) { index in
				HStack {
					TextField("Term", text: fields.term(key, at: index), axis: .vertical).autocorrectionDisabled()
					Button("Remove term \(index + 1)", systemImage: "minus.circle", role: .destructive) {
						fields.removeTerm(key, at: index)
					}.labelStyle(.iconOnly).buttonStyle(.plain)
				}
			}.id(fields.structure)
			Button("Add Term", systemImage: "plus") { fields.appendTerm(key) }
		}
	}
}
