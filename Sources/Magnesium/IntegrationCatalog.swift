import Foundation
import LidarrUI
import MagnesiumModule
import ProwlarrUI
import RadarrUI
import SonarrUI
import TorrentUI

extension IntegrationStore {
	@MainActor
	static func live(defaults: UserDefaults = .standard) -> IntegrationStore {
		IntegrationStore(
			catalog: [.torrents(defaults: defaults), .sonarr, .radarr(defaults: defaults), .lidarr, .prowlarr],
			defaults: defaults
		)
	}
}
