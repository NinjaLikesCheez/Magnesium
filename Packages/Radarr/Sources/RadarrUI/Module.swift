import MagnesiumModule
import SwiftUI

extension ModuleDefinition {
	public static var radarr: Self {
		.preview(id: "radarr", title: "Radarr", icon: Image("RadarrLogo", bundle: .module), summary: "Movies")
	}
}
