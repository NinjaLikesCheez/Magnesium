import SonarrAPI
import SwiftUI

extension CatalogView {
	func number(_ key: String) -> Binding<Int> {
		Binding(get: { draft[key].integer ?? 0 }, set: { draft[key] = .int($0) })
	}
	@ViewBuilder var profileTools: some View {
		if let id = original["id"].integer {
			Text("Used by \(usage.filter {$0["qualityProfileId"].integer==id}.count) series")
			Button("Duplicate") {
				original = .null; draft["id"] = .int(0); draft["name"] = .text(draft["name"].string + " Copy")
			}
		}
		Toggle("Allow upgrades", isOn: flag("upgradeAllowed"))
		Picker("Upgrade until", selection: number("cutoff")) {
			let rows = draft["items"].items
			ForEach(rows.indices, id: \.self) { index in
				let row = rows[index]
				if row["allowed"].enabled, let id = row.qualityID { Text(row.qualityName).tag(id) }
			}
		}
		if !draft.validCutoff { Text("The cutoff is disabled. Choose an allowed cutoff before saving.") }
		Section("Qualities · lowest first") {
			QualityOrder(rows: Binding(get: { draft["items"].items }, set: { draft["items"] = .list($0) }))
		}
		Section("Custom formats") {
			TextField("Minimum score", value: number("minFormatScore"), format: .number)
			TextField("Upgrade until score", value: number("cutoffFormatScore"), format: .number)
			TextField("Minimum improvement", value: number("minUpgradeFormatScore"), format: .number)
			let scores = draft["formatItems"].items
			ForEach(scores.indices, id: \.self) { index in
				LabeledContent(scores[index]["name"].string) {
					TextField(
						"Score",
						value: Binding(
							get: { scores[index]["score"].integer ?? 0 },
							set: { value in
								var next = draft["formatItems"].items; next[index]["score"] = .int(value)
								draft["formatItems"] = .list(next)
							}), format: .number)
				}
			}
		}
	}
}
private struct QualityOrder: View {
	@Binding var rows: [Wire]
	var nested = false
	var body: some View {
		ForEach(rows.indices, id: \.self) { index in
			let row = rows[index]
			Toggle(
				row.qualityName,
				isOn: Binding(
					get: { row["allowed"].enabled },
					set: { enabled in
						rows[index]["allowed"] = .flag(enabled)
						if !row["items"].items.isEmpty {
							rows[index]["items"] = .list(
								row["items"].items.map { item in
									var copy = item; copy["allowed"] = .flag(enabled); return copy
								})
						}
					}))
			Menu("Reorder " + row.qualityName) {
				Button("Higher") { rows.swapAt(index, index + 1) }.disabled(index + 1 >= rows.count)
				Button("Lower") { rows.swapAt(index, index - 1) }.disabled(index == 0)
			}
			if !nested && !row["items"].items.isEmpty {
				SonarrDisclosure(LocalizedStringKey("Group members")) {
					AnyView(
						QualityOrder(
							rows: Binding(
								get: { rows[index]["items"].items },
								set: { children in
									rows[index]["items"] = .list(children)
									rows[index]["allowed"] = .flag(children.contains { $0["allowed"].enabled })
								}), nested: true))
				}
			}
		}
	}
}
