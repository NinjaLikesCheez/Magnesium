import SwiftUI
import TautulliAPI

func fileSize(_ bytes: Int?) -> String {
	guard let bytes else { return "Size unknown" }
	return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

struct LibraryInventory: View {
	let context: BrowserContext
	let library: BrowserLibrary
	@State private var sort = BrowserSort.largest

	var body: some View {
		List {
			Section {
				Picker("Sort by", selection: $sort) {
					Text("Largest first").tag(BrowserSort.largest)
					Text("Format").tag(BrowserSort.format)
					Text("Oldest recorded play").tag(BrowserSort.oldest)
				}
				if library.historyEnabled == false { Label("History disabled", systemImage: "clock.badge.xmark") }
			} footer: {
				Text("Only retained plays are shown. Earlier plays may be missing if history was disabled or cleared.")
			}
			BrowserPages(empty: "No inventory returned") { [sort] start in
				try await context.client.browserInventory(section: library.id, sort: sort, start: start)
			} content: { model in
				let suspects = Self.suspects(model.rows)
				Section {
					LabeledContent("Scanned size", value: fileSize(model.bytes))
					if let date = model.scanned {
						LabeledContent("Last scan", value: date.formatted())
					} else {
						Text("Scan date unknown")
					}
					Text("Loaded \(model.rows.count) of \(model.total?.formatted() ?? "unknown") reported items")
				} footer: {
					Text(
						"""
						The scan may be incomplete. Versions share one item. Possible duplicates are separate loaded \
						items with matching IDs or similar titles and years. They may be different editions. \
						Nothing is deleted.
						""")
				}
				ForEach(model.rows) { item in
					MediaLink(context: context, item: item, inventory: true, suspected: suspects.contains(item.id))
				}
			}.id(sort)
		}
		.navigationTitle("Media Inventory")
		.privacySensitive()
	}

	static func suspects(_ rows: [LibraryMedia]) -> Set<String> {
		var first: [String: String] = [:]
		var matches = Set<String>()
		for item in rows {
			guard item.title != "Unavailable item" else { continue }
			let key = item.guid ?? "\(item.kind):\(item.title.lowercased()):\(item.year ?? "?")"
			if let other = first[key], other != item.id {
				matches.insert(other)
				matches.insert(item.id)
			} else {
				first[key] = item.id
			}
		}
		return matches
	}
}
