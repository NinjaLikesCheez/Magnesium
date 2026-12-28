import Common
import MagnesiumModule
import Observation
import SwiftUI
@_exported import TorrentManager

extension ModuleDefinition {
	public static func torrents(defaults: UserDefaults, keychain: any Keychain = SystemKeychain()) -> Self {
		Self(
			id: "torrents", title: "Torrents", icon: Image("DelugeLogo", bundle: .module), summary: "Deluge servers",
			migrate: {
				let preferences = TorrentPreferences(userDefaults: defaults, keychain: keychain)
				return !preferences.servers.isEmpty
			},
			make: { _ in
				TorrentModule(preferences: .init(userDefaults: defaults, keychain: keychain))
			}
		)
	}
}

@MainActor
@Observable
public final class TorrentModule: MagnesiumFeatureModule {
	let session: TorrentSession
	let preferences: TorrentPreferences
	private(set) var manager: TorrentManager

	public var activation: UUID { session.activationID }

	public var refreshInterval: TimeInterval { preferences.autoRefreshInterval }

	public func poll() async {
		await manager.poll(interval: refreshInterval)
	}

	public convenience init() {
		self.init(preferences: .init(userDefaults: .standard, keychain: SystemKeychain()))
	}

	init(
		preferences: TorrentPreferences,
		makeClient: @escaping @MainActor (TorrentServer) throws(TorrentSession.Error) -> any TorrentClient = TorrentSession
			.client(server:)
	) {
		self.preferences = preferences
		session = .init(deferredRestoration: preferences, makeClient: makeClient)
		manager = .init(session: session, preferences: preferences)
		session.onActivation = { [weak self] in
			guard let self else { return }
			manager = .init(session: session, preferences: preferences)
		}
	}

	public func root(name: String, menu: AnyView) -> some View {
		TorrentRoot(module: self, menu: menu)
	}

	public var entry: TorrentsListFlow {
		.init(session: session, preferences: preferences, manager: manager)
	}

	public var settings: TorrentSettingsFlow {
		.init(preferences: preferences, session: session)
	}

	public var onboarding: TorrentOnboardingFlow {
		.init(preferences: preferences, session: session)
	}

	public var isEnabled: Bool {
		session.server != nil
	}

	public var needsRestoration: Bool { session.needsRestoration }

	public func restoreIfNeeded() async throws(TorrentPreferences.Error) {
		try await session.restoreIfNeeded {
			#if canImport(UIKit)
				UIApplication.shared.isProtectedDataAvailable
			#else
				true
			#endif
		}
	}

	public func reset() throws {
		try preferences.reset()
		session.reset()
	}
}
