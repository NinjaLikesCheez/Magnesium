import Common
import MagnesiumModule
import SwiftUI

#if DEBUG
	// Hosted tests drive the same models installed by SwiftUI, including navigation and view-bound tasks.
	enum RadarrScreen {
		case setup(ConnectionForm.Model)
		case movies(Movies.Model)
		case detail(MovieDetail.Model)
	}

	extension EnvironmentValues {
		@Entry var radarrScreen: @MainActor @Sendable (RadarrScreen) -> Void = { _ in }
	}
#endif

extension EnvironmentValues {
	@Entry var radarrInstallationName = "Radarr"
}

extension ModuleDefinition {
	public static var radarr: Self { radarr(defaults: .standard) }

	public static func radarr(defaults: UserDefaults) -> Self {
		radarr(defaults: defaults, store: SystemKeychain())
	}

	static func radarr(
		defaults: UserDefaults, store: any Keychain,
		makeSession: @escaping @MainActor (UUID, any Keychain) -> RadarrSession = {
			RadarrSession(installationID: $0, store: $1)
		}
	) -> Self {
		// Cleanup also runs for unopened installations. Don't start a session just to remove one.
		var invalidations: [UUID: @MainActor (Bool) -> Void] = [:]
		return Self(
			id: "radarr", title: "Radarr", icon: Image("RadarrLogo", bundle: .module), summary: "Movies",
			allowsMultiple: true,
			cleanup: { id in
				do {
					try RadarrSession.removeCredentials(installationID: id, store: store)
				} catch {
					invalidations[id]?(false)
					throw error
				}
				invalidations.removeValue(forKey: id)?(true)
				defaults.removeObject(forKey: TabLayout.key(id))
				defaults.removeObject(forKey: MovieChoices.key(id))
			},
			make: { id in
				let session = makeSession(id, store)
				invalidations[id] = { [weak session] removed in session?.invalidateForRemoval(removed: removed) }
				return RadarrModule(session: session, defaults: defaults)
			})
	}
}

struct RadarrModule: MagnesiumFeatureModule {
	enum Destination { case setup, tabs }
	let session: RadarrSession
	let defaults: UserDefaults
	var destination: Destination { session.isConfigured ? .tabs : .setup }

	func root(name: String, menu: AnyView) -> some View {
		Group {
			switch destination {
			case .setup:
				ModuleStack(menu: menu) { ConnectionForm(session: session, name: name) }
			case .tabs:
				RadarrTabs(session: session, name: name, menu: menu, defaults: defaults) {
					Movies(session: session, name: name, defaults: defaults) { id, covers in
						AnyView(MovieDetail(id: id, session: session, covers: covers, name: name).id(id))
					}
				}
				.environment(\.radarrInstallationName, name)
				.modifier(CommandObservation(commands: session.commands))
				.radarrUpdates(session, .commands) { [commands = session.commands] in commands.eventsChanged() }
				.environment(\.radarrName, name)
			}
		}
		.id(session.generation)
	}

	var settings: some View { ConnectionSettings(session: session, defaults: defaults) }
}

private struct CommandObservation: ViewModifier {
	@Environment(\.scenePhase) private var phase
	let commands: CommandJobs

	func body(content: Content) -> some View {
		let observing = phase == .active ? commands.observationID : nil
		content.task(id: observing) {
			if observing != nil { await commands.observe() }
		}
	}
}

private struct ConnectionSettings: View {
	@Environment(\.dismiss) private var dismiss
	@Environment(IntegrationStore.self) private var integrations
	let session: RadarrSession
	let defaults: UserDefaults

	var body: some View {
		let name = integrations.installed.first { $0.id == session.installationID }?.name ?? "Radarr"
		ConnectionForm(session: session, name: name) { dismiss() }
			.toolbar {
				if RadarrTab.allCases.count > 1 {
					NavigationLink("Tabs") { TabEditor(id: session.installationID, defaults: defaults) }
				}
			}
	}
}
