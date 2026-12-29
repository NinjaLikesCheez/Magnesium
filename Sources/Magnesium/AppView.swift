import MagnesiumModule
import SwiftUI
import SwiftUINavigation

struct AppView: View {
	@Environment(IntegrationStore.self) private var integrations
	@State private var model = Model()

	var body: some View {
		Group {
			if let current = integrations.selected {
				current.root(menu: switcher(current))
					.id(current.id)
			} else {
				NavigationStack {
					List { IntegrationCatalogSection() }
						.navigationTitle("Add Integration")
				}
			}
		}
		.sheet(item: $model.sheet) { _ in SettingsFlow() }
	}

	private func switcher(_ current: Integration) -> some View {
		Menu {
			Section("Integrations") {
				ForEach(integrations.installed) { item in
					Button {
						integrations.select(item.id)
					} label: {
						Label(item.name, systemImage: current.id == item.id ? "checkmark" : item.definition.systemImage)
					}
				}
			}
			Button {
				model.sheet = .settings
			} label: {
				Label("Manage Integrations", systemImage: "slider.horizontal.3")
			}
		} label: {
			Label("Integrations", systemImage: "square.grid.2x2")
		}
		.accessibilityValue(current.name)
	}

	@Observable
	final class Model {
		var sheet: Sheet?

		@CasePathable
		enum Sheet: Hashable, Identifiable {
			case settings
			var id: Self { self }
		}
	}
}
