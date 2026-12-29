import SonarrAPI
import SwiftUI

struct CatalogView: View {
	let client: Client
	let kind: Catalog
	let server: String
	@State var items: [Wire] = []
	@State var tags: [Named] = []
	@State var template: Wire = .null
	@State var schema: [Wire] = []
	@State var usage: [Wire] = []
	@State var draft: Wire = .map([:])
	@State var original: Wire = .null
	@State var specs: [Provider] = []
	@State var editing = false
	@State var busy = false
	@State var message = ""
	@State var review = false
	@State var removing = false
	@State var selected = Set<Int>()
	@State var json = ""
	@State var bulk = false
	@State var include = false
	var body: some View {
		Form {
			if busy { ProgressView() }
			if !message.isEmpty { Text(message) }
			if editing {
				TextField(kind == .tags ? "Label" : "Name", text: text(kind.nameKey))
				if kind == .tags {
					ForEach(Catalog.usage(usage.first { $0["id"] == original["id"] } ?? .null), id: \.self) { Text($0) }
				} else if kind == .profiles {
					profileTools
				} else {
					conditions
				}
				if kind == .formats { formatTools }
				Section(server) {
					Button("Save") {
						removing = false; review = true
					}
					if original["id"].integer != nil {
						Button("Delete", role: .destructive) {
							removing = true; review = true
						}
					}
					Button("Cancel") { editing = false }
				}
			} else {
				if kind == .formats { bulkTools }
				Button("Create") { edit(.null) }
				ForEach(items.indices, id: \.self) { index in
					if kind == .formats, let id = items[index]["id"].integer {
						Toggle(
							items[index]["name"].string,
							isOn: Binding(
								get: { selected.contains(id) }, set: { if $0 { selected.insert(id) } else { selected.remove(id) } }))
						Button("Edit " + items[index]["name"].string) { edit(items[index]) }
					} else {
						Button(items[index][kind.nameKey].string) { edit(items[index]) }
					}
				}
			}
		}.navigationTitle(kind.title).disabled(busy)
			.task { await load() }
			.confirmationDialog(
				(removing ? "Delete from " : "Save on ") + server + "?", isPresented: $review, titleVisibility: .visible
			) {
				Button(removing ? "Delete" : "Save", role: removing ? .destructive : nil) { Task { await load(write: true) } }
			}
	}
	func text(_ key: String) -> Binding<String> { Binding(get: { draft[key].string }, set: { draft[key] = .text($0) }) }
	func flag(_ key: String) -> Binding<Bool> { Binding(get: { draft[key].enabled }, set: { draft[key] = .flag($0) }) }
	@ViewBuilder var conditions: some View {
		if kind == .rules {
			TagPicker(
				tags: tags,
				selection: Binding(
					get: { Set(draft["tags"].items.compactMap(\.integer)) },
					set: { draft["tags"] = .list($0.sorted().map(Wire.int)) }), source: client)
			Toggle("Remove tags automatically", isOn: flag("removeTagsAutomatically"))
			Text("Sonarr can remove these tags from shows that no longer match.")
		}
		Menu("Add Condition") {
			ForEach(schema.indices, id: \.self) { index in
				Button(Provider(schema[index]).title) { specs.append(Provider(schema[index])) }
			}
		}
		ForEach($specs) { $spec in
			Section(spec.resource["implementation"].string) {
				TextField(
					"Condition name",
					text: Binding(get: { spec.resource["name"].string }, set: { spec.resource["name"] = .text($0) }))
				Toggle(
					"Required",
					isOn: Binding(get: { spec.resource["required"].enabled }, set: { spec.resource["required"] = .flag($0) }))
				Toggle(
					"Negate",
					isOn: Binding(get: { spec.resource["negate"].enabled }, set: { spec.resource["negate"] = .flag($0) }))
				Button("Remove Condition") {
					let id = spec.id; specs.removeAll { $0.id == id }
				}
			}
			ProviderFields(client: client, type: .indexer, draft: $spec)
		}
	}
	func edit(_ item: Wire) {
		original = item; draft = item == .null ? .map([:]) : item
		if kind == .profiles { draft = (item == .null ? template : item).addingFormats(schema) }
		specs = draft["specifications"].items.map(Provider.init)
		editing = true; message = ""
	}
	func load(write: Bool = false) async {
		guard !busy else { return }
		busy = true; defer { busy = false }
		do {
			if write {
				if kind == .rules || kind == .formats { draft["specifications"] = .list(specs.map(\.resource)) }
				if kind == .profiles && !removing {
					let fresh: [Wire] = try await client.get("customformat")
					guard draft.validCutoff, fresh == schema else {
						message = "Choose an enabled cutoff and refresh changed formats."; return
					}
				}
				try await client.writeCatalog(kind, original: original, value: draft, delete: removing)
				editing = false
			}
			items = try await client.get(kind.rawValue)
			if kind == .profiles {
				template = try await client.get("qualityprofile/schema")
				schema = try await client.get("customformat")
				usage = try await client.get("series")
				message = ""
				return
			}
			if kind == .formats { usage = try await client.get("qualityprofile") }
			if kind == .tags {
				usage = try await client.get("tag/detail")
			} else {
				schema = try await client.get(kind.rawValue + "/schema"); tags = try await client.tags()
			}
			message = ""
		} catch { message = "Unable to verify changes. Check for duplicate names, in-use items or newer server data." }
	}
}
