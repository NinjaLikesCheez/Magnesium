import Foundation
import RadarrAPI

extension ProviderManagement {
	struct Receipt: Sendable {
		var id: Int?
		var sync: ServiceProviderSync?
	}
}

extension ProviderManagement.Review: Equatable {
	private var configValue: FilterValue { config.map { .object($0.values) } ?? .null }

	static func == (lhs: Self, rhs: Self) -> Bool {
		guard lhs.action == rhs.action, lhs.syncRevision == rhs.syncRevision,
			lhs.selection == rhs.selection, lhs.bulk.ids == rhs.bulk.ids,
			FilterValue.object(lhs.bulk.changes).matchesProviderValue(.object(rhs.bulk.changes)),
			lhs.targets.elementsEqual(rhs.targets, by: { $0.matchesReview($1) }),
			lhs.configValue.matchesProviderValue(rhs.configValue) else { return false }
		if let item = lhs.item { return rhs.item?.matchesReview(item) == true }
		return rhs.item == nil
	}

	func submit(
		_ client: RadarrClient, kind: ProviderKind, rows: [ProviderResource]
	) async throws -> ProviderManagement.Receipt {
		switch action {
		case .save:
			guard let item else { throw RadarrError.validation }
			let id = try await client.saveProvider(item, kind: kind)
			guard item.id != 0 || !rows.contains(where: { $0.id == id }) else { throw RadarrWriteError.uncertain }
			return .init(id: id)
		case .remove:
			guard let item else { throw RadarrError.validation }
			try await client.removeProvider(item.id, kind: kind)
		case .bulk:
			try await client.updateProviders(bulk, kind: kind, rows: rows)
		case .bulkRemove:
			try await client.removeProviders(bulk.ids, kind: kind)
		case .globals:
			guard let config else { throw RadarrError.validation }
			try await client.saveProviderConfig(config, kind: kind)
		case .sync: return .init(sync: try await client.syncProviderRSS())
		case .test: throw RadarrError.validation
		}
		return .init()
	}

	func matches(_ fresh: ProviderResource?, kind: ProviderKind) -> Bool {
		guard let fresh, let item, fresh.name.utf8.elementsEqual(item.name.utf8),
			fresh["implementation"] == item["implementation"], fresh["configContract"] == item["configContract"],
			fresh["tags"].items.map(\.string).sorted() == item["tags"].items.map(\.string).sorted(),
			kind == .notification || fresh["priority"] == item["priority"],
			kind.switches.allSatisfy({ !item.supports($0, kind: kind) || fresh[$0] == item[$0] }) else { return false }
		return item.fields.allSatisfy { field in
			guard let saved = fresh.fields.first(where: { $0["name"] == field["name"] }) else { return false }
			if saved["value"] == .text("********") && ProviderField(row: field, selection: selection).sensitive {
				return !field["value"].string.isEmpty || !field["value"].items.isEmpty
			}
			if field["value"] == .text("") && saved["value"] == .null { return true }
			return field["value"].matchesProviderValue(saved["value"])
		}
	}
}

extension ProviderManagement.Action {
	var title: String {
		switch self {
		case .save: "Save Provider"
		case .remove: "Remove Provider"
		case .bulk: "Apply Bulk Changes"
		case .bulkRemove: "Remove Selected Providers"
		case .sync: "Start RSS Sync"
		case .test: "Test Without Saving"
		case .globals: "Save Global Settings"
		}
	}

	func warning(_ kind: ProviderKind) -> String {
		switch self {
		case .save:
			kind == .notification
				? "Saving an enabled connection can make Radarr send a real notification during validation."
				: "Radarr may contact the service to validate enabled settings before saving."
		case .test:
			kind == .notification
				? "This test may send a real notification or run a script. No settings are saved."
				: "Radarr will contact the service using the draft settings. No settings are saved."
		case .bulk: "Only the listed settings change. Radarr can apply bulk changes without testing connections."
		case .bulkRemove: "Radarr will remove the listed connections and their saved settings. This cannot be undone."
		case .remove: "This removes the saved connection and its settings from Radarr. Unsaved edits are discarded."
		case .sync: "Radarr will check RSS feeds now using saved settings. Matching releases can start downloads."
		case .globals: "These settings affect every provider of this type, not just one connection."
		}
	}
}

extension ProviderManagement {
	static let labels = [
		"enable": "Enabled", "enableRss": "RSS", "enableAutomaticSearch": "Automatic search",
		"enableInteractiveSearch": "Interactive search", "removeCompletedDownloads": "Remove completed downloads",
		"removeFailedDownloads": "Remove failed downloads", "onGrab": "Grab", "onDownload": "Import",
		"onUpgrade": "Upgrade", "onRename": "Rename", "onMovieAdded": "Movie added", "onMovieDelete": "Movie deleted",
		"onMovieFileDelete": "Movie file deleted", "onMovieFileDeleteForUpgrade": "File removed for upgrade",
		"onHealthIssue": "Health issue", "includeHealthWarnings": "Include health warnings",
		"onHealthRestored": "Health restored", "onApplicationUpdate": "Radarr update",
		"onManualInteractionRequired": "Manual interaction required", "priority": "Priority", "tags": "Replace tags",
		"enableCompletedDownloadHandling": "Handle completed downloads", "autoRedownloadFailed": "Retry failed downloads",
		"autoRedownloadFailedFromInteractiveSearch": "Retry failed interactive downloads",
		"rssSyncInterval": "RSS interval (minutes)", "minimumAge": "Minimum age (minutes)",
		"retention": "Retention (days)", "maximumSize": "Maximum size (MB)",
	]
}
