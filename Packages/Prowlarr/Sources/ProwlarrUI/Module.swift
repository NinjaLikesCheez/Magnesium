import MagnesiumModule
import SwiftUI

extension ModuleDefinition {
	public static var prowlarr: Self {
		.preview(id: "prowlarr", title: "Prowlarr", icon: Image("ProwlarrLogo", bundle: .module), summary: "Indexers")
	}
}
