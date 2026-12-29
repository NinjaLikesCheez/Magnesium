import LidarrUI
import MagnesiumModule
import ProwlarrUI
import RadarrUI
import SonarrUI
import TorrentUI

extension IntegrationStore {
	@MainActor
	static func live() -> IntegrationStore {
		IntegrationStore(
			catalog: [.torrents(defaults: .standard), .sonarr, .radarr, .lidarr, .prowlarr],
			defaults: .standard
		)
	}
}
