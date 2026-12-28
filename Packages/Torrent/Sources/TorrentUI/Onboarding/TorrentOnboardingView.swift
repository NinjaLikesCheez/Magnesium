import SwiftUI

struct TorrentOnboardingView: View {
	@Environment(TorrentOnboardingFlow.Model.self) var model
	@Environment(TorrentPreferences.self) var preferences
	@Environment(TorrentSession.self) var session
	@Environment(\.horizontalSizeClass) var horizontalSizeClass
	@Environment(\.accessibilityReduceMotion) var reduceMotion

	var body: some View {
		ScrollView {
			VStack(spacing: 20) {
				Image("Icon").resizable().scaledToFit().frame(maxWidth: 180).accessibilityHidden(true)
				Text("Magnesium")
					.font(.largeTitle.bold())
					.overlay {
						if !reduceMotion {
							AnimatedMeshGradientView().mask { Text("Magnesium").font(.largeTitle.bold()) }
						}
					}
				if let error = session.restorationError {
					Text(error.title).font(.headline)
					Text(error.subtitle)
				} else {
					Text(preferences.servers.isEmpty ? "Add your first torrent client" : "Choose a server to connect")
				}
				if !preferences.servers.isEmpty {
					Button("Manage Servers") { show(.manage) }
				}
				Button("Add Deluge Server") { show(.addDeluge) }
			}
			.buttonStyle(.glass)
			.multilineTextAlignment(.center)
			.padding()
			.frame(maxWidth: .infinity)
		}
		.defaultScrollAnchor(.center, for: .alignment)
	}

	private func show(_ destination: TorrentOnboardingFlow.Model.Destination) {
		if horizontalSizeClass == .compact { model.destination = destination } else { model.sheet = destination }
	}
}
