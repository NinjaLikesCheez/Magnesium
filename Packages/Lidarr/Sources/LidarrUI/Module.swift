import MagnesiumModule
import SwiftUI

extension ModuleDefinition {
	public static var lidarr: Self {
		.preview(id: "lidarr", title: "Lidarr", icon: Image("LidarrLogo", bundle: .module), summary: "Music")
	}
}
