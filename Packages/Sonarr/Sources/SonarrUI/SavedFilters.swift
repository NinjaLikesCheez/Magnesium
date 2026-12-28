import SonarrAPI
import SwiftUI

struct SavedFilters: View {
	let library: Library
	@State private var draft: SavedFilter?
	@State private var tags: [Named] = []
	@State private var profiles: [Named] = []
	var body: some View {
		List {
			if library.filtersFailed { Text("Unable to refresh filters. Pull to retry.") }
			ForEach(library.saved) { item in
				Button(item.label) { draft = item }
			}
			Button("Create Filter") { draft = SavedFilter() }
		}
		.navigationTitle("Saved Filters")
		.task {
			await library.readFilters()
			tags = (try? await library.client.tags()) ?? []
			profiles = (try? await library.client.profiles()) ?? []
		}
		.refreshable { await library.readFilters() }
		.sheet(
			item: $draft, onDismiss: { Task { await library.readFilters() } },
			content: { item in
				FilterForm(library: library, tags: tags, profiles: profiles, original: item, draft: item)
			})
	}
}
private struct FilterForm: View {
	let library: Library
	let tags, profiles: [Named]
	let original: SavedFilter
	@State var draft: SavedFilter
	@State private var busy = false
	@State private var deleting = false
	@State private var message: String?
	@State private var uncertain = false
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		NavigationStack {
			Form {
				if let message { Text(message) }
				TextField("Filter name", text: $draft.label)
				if !original.filters.allSatisfy({ SeriesRule($0).valid }) {
					Text("This filter contains rules Magnesium cannot edit safely. Edit it in Sonarr.")
				} else {
					ForEach(draft.filters.indices, id: \.self) { index in
						Section {
							RuleForm(
								tags: tags, profiles: profiles,
								raw: Binding(
									get: {
										draft.filters.indices.contains(index) ? draft.filters[index] : .null
									}, set: { if draft.filters.indices.contains(index) { draft.filters[index] = $0 } }))
							Button("Remove Rule", role: .destructive) { draft.filters.remove(at: index) }
						}
					}
					Button("Add Rule") {
						draft.filters.append(.map(["key": .text("title"), "type": .text("contains"), "value": .list([])]))
					}
					Button("Save on " + library.serverName) { Task { await change(false) } }.disabled(!draft.valid || uncertain)
				}
				if original.id != nil {
					Button("Delete Filter", role: .destructive) { deleting = true }.disabled(uncertain)
				}
			}
			.navigationTitle("Series Filter")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			.interactiveDismissDisabled(busy).disabled(busy)
			.confirmationDialog(
				"Delete \(original.label) from \(library.serverName)?", isPresented: $deleting, titleVisibility: .visible
			) {
				Button("Delete", role: .destructive) { Task { await change(true) } }
			}
		}
	}
	private func change(_ remove: Bool) async {
		guard !busy, !uncertain else { return }
		busy = true
		defer { busy = false }
		do {
			try await library.client.storeFilter(draft, original: original, remove: remove)
			dismiss()
		} catch Failure.validation { message = "Sonarr rejected the filter. Review the values." } catch {
			uncertain = true; message = "Change not confirmed. Close to reload filters."
		}
	}
}

private struct RuleForm: View {
	let tags, profiles: [Named]
	@Binding var raw: Wire
	@State private var input = ""
	private var rule: SeriesRule { SeriesRule(raw) }
	var body: some View {
		Picker(
			"Field",
			selection: Binding(
				get: { rule.key },
				set: { key in
					raw["key"] = .text(key)
					raw["type"] = .text(SeriesRule(raw).operators.first ?? "equal")
					raw["value"] = .list([])
					input = ""
				})
		) {
			ForEach(SeriesRule.fields, id: \.self) { Text($0).tag($0) }
		}
		Picker(
			"Match",
			selection: Binding(
				get: { rule.kind },
				set: { kind in
					raw["type"] = .text(kind)
					if rule.date { raw["value"] = .null }
				})
		) {
			ForEach(rule.operators, id: \.self) { Text($0).tag($0) }
		}
		if rule.date {
			dateInput
		} else {
			ForEach(rule.values.indices, id: \.self) { index in
				let selected = rule.values[index]
				Button("Remove " + label(selected), role: .destructive) {
					var values = rule.values
					values.remove(at: index)
					raw["value"] = .list(values)
				}
			}
			if !options.isEmpty {
				Menu("Add Value") {
					ForEach(options.indices, id: \.self) { index in
						let item = options[index]
						Button(label(item)) { append(item) }
					}
				}
			} else {
				TextField(rule.key == "year" ? "Year" : "Value", text: $input)
				Button("Add Value") {
					if rule.key == "year" { if let year = Int(input) { append(.int(year)) } } else { append(.text(input)) }
					input = ""
				}.disabled(input.isEmpty)
			}
		}
	}
	private var options: [Wire] {
		switch rule.key {
		case "status": return ["continuing", "ended", "upcoming", "deleted"].map(Wire.text)
		case "seriesType": return ["standard", "anime", "daily"].map(Wire.text)
		case "monitored": return [.flag(true), .flag(false)]
		case "qualityProfileId", "tags": return (rule.key == "tags" ? tags : profiles).compactMap(\.id).map(Wire.int)
		default: return []
		}
	}
	private func append(_ value: Wire) {
		if !rule.values.contains(value) { raw["value"] = .list(rule.values + [value]) }
	}
	private func label(_ value: Wire) -> String {
		if rule.key == "tags" { return tags.first { $0.id == value.integer }?.label ?? value.string }
		if rule.key == "qualityProfileId" { return profiles.first { $0.id == value.integer }?.name ?? value.string }
		return value.string
	}
	@ViewBuilder private var dateInput: some View {
		if ["lessThan", "greaterThan"].contains(rule.kind) {
			TextField("YYYY-MM-DD", text: Binding(get: { raw["value"].string }, set: { raw["value"] = .text($0) }))
		} else {
			let current = raw["value"]
			let unit = current["time"].string.isEmpty ? "days" : current["time"].string
			TextField(
				"Amount",
				text: Binding(
					get: { current["value"].string },
					set: { text in
						raw["value"] = .map(["time": .text(unit), "value": Int(text).map(Wire.int) ?? .null])
					}))
			Picker(
				"Unit",
				selection: Binding(
					get: { unit },
					set: { value in
						raw["value"] = .map(["time": .text(value), "value": current["value"]])
					})
			) {
				ForEach(["seconds", "minutes", "hours", "days", "weeks", "months"], id: \.self) { Text($0).tag($0) }
			}
		}
	}
}

extension Library {
	func readFilters() async {
		let ticket = UUID()
		filterTicket = ticket
		do {
			let result = try await client.savedFilters()
			guard !Task.isCancelled, filterTicket == ticket else { return }
			saved = result
			filtersFailed = false
			if !result.contains(where: { $0.id == choices.custom && $0.valid }) { choices.custom = nil }
		} catch { if !Task.isCancelled && filterTicket == ticket { filtersFailed = true } }
	}
}
