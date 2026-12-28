import Common
import CommonUI
import SwiftUI
import SwiftUINavigation
import TorrentUI

public struct SettingsListView: View {
	@Environment(AppModules.self) private var modules: AppModules
	@Environment(\.dismiss) private var dismiss

	@State private var model = Model()

	public var body: some View {
		@Bindable var model = model

		List {
			modulesSection
		}
		.navigationTitle("Settings")
		.navigationDestination(item: $model.destination.moduleSettings) { moduleType in
			switch moduleType {
			case let .torrent(module):
				module.settings
			}
		}
		.toolbar {
			#if os(macOS)
				ToolbarItem(placement: .primaryAction) {
					Button("Done") {
						dismiss()
					}
				}
			#else
				ToolbarItem(placement: .topBarTrailing) {
					Button("Done") {
						dismiss()
					}
				}
			#endif
		}
	}

	var modulesSection: some View {
		Section("Modules") {
			ForEach(modules.modules) { module in
				NavigationButton(module.rawValue.name) {
					model.destination = .moduleSettings(module)
				}
			}
		}
	}

}

extension SettingsListView {
	@Observable
	final class Model {
		var destination: Destination?

		init() {}

		/// Navigation destinations for the Settings feature.
		@CasePathable
		enum Destination: Hashable {
			case moduleSettings(AppModules.ModuleType)
		}

	}
}
