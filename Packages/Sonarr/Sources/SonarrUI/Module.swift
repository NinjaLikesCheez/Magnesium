import Common
import MagnesiumModule
import SonarrAPI
import SwiftUI

extension ModuleDefinition {
	public static var sonarr: Self {
		sonarr(store: SystemKeychain())
	}
	static func sonarr(store: any Keychain) -> Self {
		Self(
			id: "sonarr", title: "Sonarr", icon: Image("SonarrLogo", bundle: .module), summary: "TV series",
			allowsMultiple: true,
			cleanup: { id in
				try Vault(id: id, store: store).forget()
				UserDefaults.standard.removeObject(forKey: RotateKey.key(id))
				UserDefaults.standard.removeObject(forKey: ReleaseOptions.key(id))
				UserDefaults.standard.removeObject(forKey: Jobs.key(id))
				UserDefaults.standard.removeObject(forKey: TabLayout.key(id))
				UserDefaults.standard.removeObject(forKey: Library.preferenceKey(id))
				UserDefaults.standard.removeObject(forKey: AddSeriesForm.preferenceKey(id))
				UserDefaults.standard.removeObject(forKey: ScheduleSettings.key(id))
			},
			make: { id in
				SonarrModule(session: Session(vault: Vault(id: id, store: store)))
			})
	}
}

@Observable @MainActor final class Session {
	let vault: Vault
	private(set) var library: Library?
	private(set) var schedule: Schedule?
	private(set) var client: Client?
	private(set) var revision = UUID()
	private(set) var restored = false
	private(set) var problem: Problem?
	init(vault: Vault) { self.vault = vault }
	func restore() {
		guard !restored else { return }
		do {
			client = try vault.load()?.client()
			schedule = client.map { Schedule(id: vault.id, client: $0) }
			library = client.map { Library(id: vault.id, client: $0) }
			restored = true
			problem = nil
		} catch { problem = Problem(error) }
	}
	func reconnect() {
		revision = UUID()
		library?.stop()
		library = nil
		schedule = nil
		client = nil
		restored = false
		restore()
	}
}

private struct SonarrModule: MagnesiumFeatureModule {
	let session: Session

	func mediaDestination(for reference: MediaReference, name: String) -> AnyView? {
		guard let lookup = EpisodeLookup(reference) else { return nil }
		return AnyView(LinkedEpisode(session: session, name: name, lookup: lookup).id(reference))
	}

	func root(name: String, menu: AnyView) -> some View {
		Group {
			if let library = session.library, let schedule = session.schedule {
				AccessGate(library: library, schedule: schedule, name: name, menu: menu)
					.monitoringAlert(library)
			} else {
				ModuleStack(menu: menu) {
					Group {
						if let problem = session.problem {
							ProblemView(problem: problem, retry: session.restore)
						} else if session.restored {
							ConnectionForm(vault: session.vault, name: name, changed: session.reconnect)
						} else {
							ProgressView("Opening Sonarr")
						}
					}.navigationTitle(name)
				}
			}
		}.task { session.restore() }
			.id(session.revision)
	}
	var settings: some View { ConnectionSettings(session: session) }
}

private struct ConnectionSettings: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(IntegrationStore.self) private var integrations
	let session: Session
	var body: some View {
		let name = integrations.installed.first { $0.id == session.vault.id }?.name ?? "Sonarr"
		ConnectionForm(vault: session.vault, name: name, jobs: session.library?.jobs) {
			session.reconnect()
			dismiss()
		}.task { session.restore() }
	}
}

extension View {
	func monitoringAlert(_ library: Library) -> some View {
		alert(
			"Monitoring",
			isPresented: Binding(
				get: { library.monitorMessage != nil }, set: { if !$0 { library.monitorMessage = nil } })
		) {
			Button("OK") { library.monitorMessage = nil }
		} message: {
			Text(library.monitorMessage ?? "")
		}
	}
}
