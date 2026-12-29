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
				Picker("Integration", selection: Binding(get: { current.id }, set: { integrations.select($0) })) {
					ForEach(integrations.installed) { item in
						Label {
							Text(item.name)
						} icon: {
							item.definition.icon
						}
						.tag(item.id)
					}
				}
				.pickerStyle(.inline)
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
