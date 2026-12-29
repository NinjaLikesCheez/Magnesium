import SonarrAPI
import SwiftUI

enum ConnectEvent: String, CaseIterable {
	case onGrab, onDownload, onUpgrade, onImportComplete, onRename, onSeriesAdd, onSeriesDelete
	case onEpisodeFileDelete, onEpisodeFileDeleteForUpgrade, onHealthIssue, onHealthRestored
	case includeHealthWarnings, onApplicationUpdate, onManualInteractionRequired
	var title: String {
		switch self {
		case .onGrab: "Release grabbed"
		case .onDownload: "Episode imported"
		case .onUpgrade: "Include upgrades"
		case .onImportComplete: "Import completed"
		case .onRename: "Files renamed"
		case .onSeriesAdd: "Series added"
		case .onSeriesDelete: "Series deleted"
		case .onEpisodeFileDelete: "Episode file deleted"
		case .onEpisodeFileDeleteForUpgrade: "Include deletions during upgrades"
		case .onHealthIssue: "Health issue"
		case .onHealthRestored: "Health restored"
		case .includeHealthWarnings: "Include warnings"
		case .onApplicationUpdate: "Application updated"
		case .onManualInteractionRequired: "Manual intervention required"
		}
	}
	func available(_ settings: Wire) -> Bool {
		let capability = "supports" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()
		if self == .includeHealthWarnings {
			return settings["supportsOnHealthIssue"].enabled
				&& (settings["onHealthIssue"].enabled || settings["onHealthRestored"].enabled)
		}
		guard settings[capability].enabled else { return false }
		switch self {
		case .onUpgrade: return settings["onDownload"].enabled
		case .onEpisodeFileDeleteForUpgrade: return settings["onEpisodeFileDelete"].enabled
		default: return true
		}
	}
	static func active(_ resource: Wire) -> [Self] {
		allCases.filter { $0.available(resource) && resource[$0.rawValue].enabled }
	}
}

extension ProviderEditor {
	var triggers: some View {
		Section {
			ForEach(ConnectEvent.allCases, id: \.rawValue) { event in
				if event.available(draft.resource) { flag(event.rawValue, event.title) }
			}
		} header: {
			Text("Sonarr events")
		} footer: {
			if ConnectEvent.active(draft.resource).isEmpty { Text("No active events. This provider will be disabled.") }
			Text("Sent by Sonarr, independent of this device’s notification permissions. A test may send a real message.")
		}
	}
}
