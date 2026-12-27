import Common
import CommonUI
import SwiftUI
import SwiftUINavigation

public struct TorrentSettingsListView: View {
	@Environment(TorrentSession.self) private var session: TorrentSession
	@Environment(TorrentPreferences.self) private var preferences: TorrentPreferences

	@State private var model: Model = .init()
	public var body: some View {
		List {
			Section("Servers") {
				ForEach(preferences.servers) { server in
					HStack {
						Button {
							activate(server)
						} label: {
							Label(server.name, systemImage: session.server?.id == server.id ? "checkmark.circle.fill" : "server.rack")
						}
						.accessibilityValue(session.server?.id == server.id ? "Connected" : "Connect")
						.disabled(session.server?.id == server.id || server.type != .deluge)
						Spacer()
						Button {
							do throws(TorrentPreferences.Error) {
								model.destination = .edit(try preferences.loadCredentials(for: server))
							} catch { model.error = .preferences(error) }
						} label: {
							Label("Edit \(server.name)", systemImage: "info.circle").labelStyle(.iconOnly)
						}
					}
					.buttonStyle(.borderless)
				}
				Button("Add Deluge Server") { model.destination = .add }
			}
			generalSection
		}
		.navigationTitle("Torrent Settings")
		.navigationDestination(item: $model.destination) { destination in
			Group {
				switch destination {
				case .add: EditDelugeServerView()
				case let .edit(server): EditDelugeServerView(server)
				}
			}
			.environment(preferences)
			.environment(session)
		}
		.panel(item: $model.error) { error in
			switch error {
			case let .preferences(value): ErrorPanelCard(error: value) { model.error = nil }
			case let .session(value): ErrorPanelCard(error: value) { model.error = nil }
			}
		}
	}

	private func activate(_ server: TorrentServer) {
		do {
			let configuration = try preferences.loadCredentials(for: server)
			do throws(TorrentSession.Error) {
				try session.setServer(configuration)
			} catch { model.error = .session(error) }
		} catch { model.error = .preferences(error) }
	}

	var generalSection: some View {
		@Bindable var preferences = preferences
		return Section("General") {
			Picker(
				"Refresh Interval",
				selection: $preferences.autoRefreshInterval
			) {
				Text("Never").tag(0.0)
				Text("2 seconds").tag(2.0)
				Text("5 seconds").tag(5.0)
				Text("10 seconds").tag(10.0)
				Text("30 seconds").tag(30.0)
				Text("1 minute").tag(60.0)
				Text("5 minutes").tag(300.0)
			}

			Toggle("Automatically detect magnet links", isOn: $preferences.automaticallyLookForMagnetLinks)

			#if !os(macOS)
				Button {
					Task {
						// Create the URL that deep links to your app's custom settings.
						if let url = URL(string: UIApplication.openSettingsURLString) {
							// Ask the system to open that URL.
							await UIApplication.shared.open(url)
						}
					}
				} label: {
					Text("Change system prompt behaviour")
				}
			#endif
		}
	}

	@Observable
	final class Model {
		var destination: Destination?
		var error: Error?

		@CasePathable
		enum Destination: Hashable {
			case add
			case edit(TorrentServer)
		}

		@CasePathable
		enum Error: Hashable, Identifiable {
			case preferences(TorrentPreferences.Error)
			case session(TorrentSession.Error)
			var id: Self { self }
		}
	}
}
