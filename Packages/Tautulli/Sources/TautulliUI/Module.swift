import MagnesiumModule
import SwiftUI

extension ModuleDefinition {
	public static var tautulli: Self {
		let directory = ServerDirectory()
		return Self(
			id: "tautulli", title: "Tautulli", icon: Image(systemName: "chart.bar.xaxis"), summary: "Plex activity",
			allowsMultiple: true,
			cleanup: { id in
				try directory.remove(id)
				UserDefaults.standard.removeObject(forKey: "tautulli.analytics.cards.\(id.uuidString)")
			},
			make: { TautulliModule(session: directory.session($0), directory: directory) }
		)
	}
}

private struct TautulliModule: MagnesiumFeatureModule {
	let session: ServerSession
	let directory: ServerDirectory

	func root(name: String, menu: AnyView) -> some View {
		ModuleStack(menu: menu) {
			if session.isConfigured {
				ActivityView(session: session, directory: directory, name: name)
			} else {
				ConnectionForm(session: session, name: name)
			}
		}
		.id(session.generation)
	}

	var settings: some View { ConnectionSettings(session: session) }
}

private struct ConnectionSettings: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(IntegrationStore.self) private var integrations
	let session: ServerSession

	var body: some View {
		let name = integrations.installed.first { $0.id == session.id }?.name ?? "Tautulli"
		ConnectionForm(session: session, name: name) { dismiss() }
			.id(session.generation)
	}
}
