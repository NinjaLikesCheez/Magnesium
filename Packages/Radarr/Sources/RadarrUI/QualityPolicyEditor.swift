import RadarrAPI
import SwiftUI

struct QualityPolicyEditor: View {
	let fields: ReleasePolicyFields
	private var draft: ReleasePolicy { fields.draft }
	let catalog: ReleasePolicyCatalog

	var body: some View {
		Section("Quality Profile") {
			TextField("Name", text: fields.text("name"))
			Picker("Language", selection: Binding(get: { fields.live.languageID }, set: { id in
				if let choice = catalog.choices.first(where: { $0.id == id }) {
					fields.update { $0.selectLanguage(choice) }
				}
			})) {
				if !catalog.choices.contains(where: { $0.id == draft.languageID }) {
					Text("Unavailable").tag(draft.languageID)
				}
				ForEach(catalog.choices) { language in Text(language.name).tag(language.id) }
			}
			Toggle("Allow Upgrades", isOn: fields.flag("upgradeAllowed"))
			Picker("Upgrade Until", selection: fields.integer("cutoff")) {
				let allowed = draft.items.filter { $0[flag: "allowed"] }
				if !allowed.contains(where: { $0.qualityID == draft[int: "cutoff"] }) {
					Text("Select an allowed quality").tag(draft[int: "cutoff"])
				}
				ForEach(allowed.reversed(), id: \.qualityID) { row in Text(row.qualityName).tag(row.qualityID) }
			}
		}
		Section("Allowed Qualities") {
			Text("Best first. A group treats its members equally. Grouping enables all members if either was allowed.")
			ForEach(Array(draft.items.enumerated().reversed()), id: \.element.qualityID) { index, item in
				quality(item, at: index)
			}
		}
		Section("Custom Format Scores") {
			ReleasePolicyNumber("Minimum", value: fields.integer("minFormatScore"))
			ReleasePolicyNumber("Upgrade Until Score", value: fields.integer("cutoffFormatScore"))
			ReleasePolicyNumber("Minimum Upgrade Increase", value: fields.integer("minUpgradeFormatScore"))
			if draft.formats.isEmpty { Text("No custom formats configured.") }
			ForEach(Array(draft.formats.enumerated()), id: \.offset) { index, format in
				ReleasePolicyNumber(format[text: "name"], value: Binding(
					get: { fields.live.formats[index][int: "score"] },
					set: { score in fields.update { $0.formats[index][int: "score"] = score } }))
			}
		}
	}

	private func quality(_ item: ReleasePolicy, at index: Int) -> some View {
		VStack(alignment: .leading) {
			Toggle(item.qualityName, isOn: Binding(
				get: { fields.live.items[index][flag: "allowed"] },
				set: { allowed in fields.update { $0.items[index].setAllowed(allowed) } }))
			if !item.items.isEmpty {
				TextField("Group name", text: Binding(
					get: { fields.live.items[index].qualityName },
					set: { text in fields.update { $0.items[index][text: "name"] = text } }))
				Text(item.items.map(\.qualityName).joined(separator: ", ")).foregroundStyle(.secondary)
			}
			Menu("Order and Group", systemImage: "arrow.up.arrow.down") {
				if index < draft.items.count - 1 {
					Button("Move Up") { fields.restructure { $0.items.swapAt(index, index + 1) } }
					if item.items.isEmpty { Button("Group with Above") { fields.restructure { $0.groupWithNext(at: index) } } }
				}
				if index > 0 { Button("Move Down") { fields.restructure { $0.items.swapAt(index, index - 1) } } }
				if item.canSplit { Button("Ungroup") { fields.restructure { $0.split(at: index) } } }
			}.accessibilityLabel("Order and group \(item.qualityName)")
		}
	}
}
