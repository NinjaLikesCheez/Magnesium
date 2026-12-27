import Common
import MagnesiumModule
import Observation
import SwiftUI
@_exported import TorrentManager

@MainActor
public class TorrentModule: MagnesiumFeatureModule, Equatable, Hashable {
	public typealias EntryPoint = TorrentsListFlow
	public typealias SettingsFlow = TorrentSettingsFlow
	public typealias OnboardingFlow = TorrentOnboardingFlow

	let session: TorrentSession
	let preferences: TorrentPreferences
	let manager: TorrentManager

	public init() {
		preferences = .init(userDefaults: .standard, keychain: SystemKeychain())
		session = .init(deferredRestoration: preferences)
		manager = .init(session: session, preferences: preferences)
	}

	public let name: String = "Torrent"

	public var icon: Image { Image(systemName: "square.and.arrow.down") }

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

	public nonisolated static func == (lhs: TorrentModule, rhs: TorrentModule) -> Bool {
		ObjectIdentifier(lhs) == ObjectIdentifier(rhs)
	}

	nonisolated public func hash(into hasher: inout Hasher) {
		// TODO: this is terrible...
		hasher.combine(name)
	}
}
