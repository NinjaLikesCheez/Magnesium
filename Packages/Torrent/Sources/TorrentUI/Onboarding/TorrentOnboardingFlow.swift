import SwiftUI
import SwiftUINavigation

public struct TorrentOnboardingFlow: View {
	@State private var model = Model()
	let preferences: TorrentPreferences
	let session: TorrentSession

	public init(preferences: TorrentPreferences, session: TorrentSession) {
		self.preferences = preferences
		self.session = session
	}

	public var body: some View {
		TorrentOnboardingView()
			.environment(model)
			.environment(preferences)
			.environment(session)
			.navigationDestination(item: $model.destination) { destination in
				content(destination)
			}
			.sheet(item: $model.sheet) { destination in
				NavigationStack { content(destination) }
			}
	}

	private func content(_ destination: Model.Destination) -> some View {
		Group {
			switch destination {
			case .addDeluge: EditDelugeServerView()
			case .manage: TorrentSettingsListView()
			}
		}
		.environment(preferences)
		.environment(session)
	}

	@Observable
	final class Model {
		var destination: Destination?
		var sheet: Destination?

		@CasePathable
		enum Destination: Hashable, Identifiable {
			case addDeluge
			case manage
			var id: Self { self }
		}
	}
}
