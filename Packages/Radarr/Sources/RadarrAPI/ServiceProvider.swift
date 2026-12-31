import Foundation

extension ProviderKind {
	package var switches: [String] {
		switch self {
		case .downloadclient: ["enable", "removeCompletedDownloads", "removeFailedDownloads"]
		case .indexer: ["enableRss", "enableAutomaticSearch", "enableInteractiveSearch"]
		case .notification: [
			"onGrab", "onDownload", "onUpgrade", "onRename", "onMovieAdded", "onMovieDelete", "onMovieFileDelete",
			"onMovieFileDeleteForUpgrade", "onHealthIssue", "includeHealthWarnings", "onHealthRestored",
			"onApplicationUpdate", "onManualInteractionRequired",
		]
		}
	}
}

extension ProviderResource {
	package func supports(_ key: String, kind: ProviderKind) -> Bool {
		guard kind.switches.contains(key) else { return false }
		switch kind {
		case .downloadclient: return true
		case .indexer: return self[key == "enableRss" ? "supportsRss" : "supportsSearch"] == .flag(true)
		case .notification:
			let event = key == "includeHealthWarnings" ? "onHealthIssue" : key
			return self["supports" + event.prefix(1).uppercased() + String(event.dropFirst())] == .flag(true)
		}
	}

	package var validCategories: Bool {
		guard supportsCategories else { return true }
		let values = fields.first { $0["name"] == .text("categories") }?["value"].items ?? []
		return !values.isEmpty && Set(values.map(\.string)).count == values.count && values.allSatisfy {
			guard case .integer(let value) = $0 else { return false }
			return value >= 0 && Int32(exactly: value) != nil
		}
	}

	package func validSettings(for kind: ProviderKind) -> Bool {
		guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			validCategories, self["tags"].items.allSatisfy({ tag in
				guard case .integer(let id) = tag else { return false }
				return validID(id)
			}) else { return false }
		if kind == .notification { return true }
		guard case .integer(let priority) = self["priority"] else { return false }
		return (1...50).contains(priority)
	}
}

package struct ServiceProviderBulk: Equatable, Sendable {
	package var ids: Set<Int>
	package var changes: [String: FilterValue]

	package init(ids: Set<Int> = [], changes: [String: FilterValue] = [:]) {
		self.ids = ids
		self.changes = changes
	}

	package func valid(for kind: ProviderKind, rows: [ProviderResource]) -> Bool {
		let selected = rows.filter { ids.contains($0.id) }
		guard kind != .notification, !ids.isEmpty, ids.allSatisfy(validID),
			Set(selected.map(\.id)) == ids, !changes.isEmpty else { return false }
		return changes.allSatisfy { key, value in
			switch (key, value) {
			case ("priority", .integer(let priority)): return (1...50).contains(priority)
			case ("tags", .list(let tags)):
				return tags.allSatisfy { if case .integer(let id) = $0 { return validID(id) }; return false }
			case (_, .flag): return selected.allSatisfy { $0.supports(key, kind: kind) }
			default: return false
			}
		}
	}

	var payload: [String: FilterValue] {
		var result = changes
		result["ids"] = .list(ids.sorted().map(FilterValue.integer))
		if changes["tags"] != nil { result["applyTags"] = .text("replace") }
		return result
	}

	package func matchingIDs(in rows: [ProviderResource]) -> Set<Int> {
		Set(rows.filter { row in
			ids.contains(row.id) && changes.allSatisfy { key, value in
				if key == "tags" { return row[key].items.map(\.string).sorted() == value.items.map(\.string).sorted() }
				return row[key] == value
			}
		}.map(\.id))
	}
}

package struct ServiceProviderConfig: Sendable, Equatable {
	package var values: [String: FilterValue]

	package func valid(for kind: ProviderKind) -> Bool {
		guard values["id"] == .integer(1) else { return false }
		switch kind {
		case .notification: return false
		case .downloadclient:
			return ["enableCompletedDownloadHandling", "autoRedownloadFailed", "autoRedownloadFailedFromInteractiveSearch"]
				.allSatisfy { if case .flag = values[$0] { return true }; return false }
		case .indexer:
			guard case .integer(let minutes) = values["rssSyncInterval"] else { return false }
			return (minutes == 0 || (10...120).contains(minutes))
				&& ["minimumAge", "retention", "maximumSize"].allSatisfy { key in
					guard case .integer(let value) = values[key] else { return values[key] == nil }
					return value >= 0 && Int32(exactly: value) != nil
				}
		}
	}
}

package struct ServiceProviderSync: Decodable, Sendable {
	package let id: Int
	let name: String
	let status: RadarrCommand.Status
	let result: String?
	package var state: String { status == .completed && result == "unsuccessful" ? "failed" : status.rawValue }
	package var active: Bool { status == .started || status == .queued }
}
