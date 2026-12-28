import MagnesiumModule
import SonarrUI
import Testing

@MainActor @Test func stableCatalogKey() {
	#expect(ModuleDefinition.sonarr.id == "sonarr")
}
