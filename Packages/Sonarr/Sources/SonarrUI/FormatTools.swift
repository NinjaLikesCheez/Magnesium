import SonarrAPI
import SwiftUI

extension CatalogView {
	@ViewBuilder var formatTools: some View {
		Toggle("Include in renaming", isOn: flag("includeCustomFormatWhenRenaming"))
		if original["id"].integer != nil {
			Button("Duplicate") {
				original = .null; draft["id"] = .int(0); draft["name"] = .text(draft["name"].string + " Copy")
			}
			effects(Set([original["id"].integer].compactMap { $0 }))
		}
		if let data = try? Catalog.portable(currentFormat) {
			#if !os(tvOS)
				ShareLink("Export JSON", item: data)
			#else
				Text(data)
			#endif
		}
	}
	var currentFormat: Wire {
		var copy = draft; copy["specifications"] = .list(specs.map(\.resource)); return copy
	}
	func effects(_ ids: Set<Int>) -> some View {
		ForEach(usage.indices, id: \.self) { index in
			let item = usage[index]
			let scores = item["formatItems"].items.filter { ids.contains($0["format"].integer ?? -1) }
			ForEach(scores.indices, id: \.self) { offset in
				Text(item["name"].string + " · " + scores[offset]["name"].string + ": " + scores[offset]["score"].string)
			}
		}
	}
	@ViewBuilder var bulkTools: some View {
		TextField("Paste format JSON", text: $json)
		Button("Preview Import") {
			do {
				let value = try Catalog.decodeFormat(json, schema: schema)
				edit(value); original = .null
			} catch { message = "Invalid, duplicate or unsupported conditions." }
		}
		if !selected.isEmpty {
			Section("\(selected.count) selected") {
				effects(selected)
				Toggle("Include when renaming", isOn: $include)
				Button("Apply to Selection") {
					removing = false; bulk = true
				}
				Button("Delete Selection", role: .destructive) {
					removing = true; bulk = true
				}
			}.confirmationDialog(
				"Change \(selected.count) formats on \(server)?", isPresented: $bulk, titleVisibility: .visible
			) {
				Button(removing ? "Delete" : "Apply", role: removing ? .destructive : nil) { Task { await changeFormats() } }
			}
		}
	}
	func changeFormats() async {
		guard !busy, !selected.isEmpty else { return }
		busy = true
		var body: Wire = .map(["ids": .list(selected.sorted().map(Wire.int))])
		if !removing { body["includeCustomFormatWhenRenaming"] = .flag(include) }
		let result = try? await client.fetch(
			"customformat/bulk", method: removing ? "DELETE" : "PUT", body: JSONEncoder().encode(body))
		busy = false; selected = []
		await load()
		if result == nil { message = "Bulk update not confirmed. Check current formats." }
	}
}
