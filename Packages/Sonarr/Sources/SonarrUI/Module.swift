import MagnesiumModule
import SwiftUI

extension ModuleDefinition {
	public static var sonarr: Self {
		.preview(id: "sonarr", title: "Sonarr", icon: Image("SonarrLogo", bundle: .module), summary: "TV series")
	}
}
