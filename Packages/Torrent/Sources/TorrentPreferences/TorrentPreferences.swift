import Common
//
//  TorrentPreferences.swift
//  Magnesium
//
//  Created by ninji on 09/04/2025.
//
import Foundation
import ObservableDefaults

// TODO: fork this or use @AppStorage or something to allow for a custom init
@ObservableDefaults
@MainActor
public final class TorrentPreferences: Preferences {
	public var autoRefreshInterval: TimeInterval = 2.0

	public var servers: [TorrentServer] = []

	public var selectedServerID: String?

	public var sortOption: TorrentSortOption = .init(property: .dateAdded)

	public var filterOptions: TorrentFilterOptions = .init()

	public var automaticallyLookForMagnetLinks: Bool = false

	@Ignore
	private var keychain: Keychain!

	public convenience init(
		userDefaults: UserDefaults? = nil,
		ignoreExternalChanges: Bool? = nil,
		prefix: String? = nil,
		ignoredKeyPathsForExternalUpdates: [PartialKeyPath<TorrentPreferences>] = [],
		keychain: Keychain
	) {
		self.init(
			userDefaults: userDefaults,
			ignoreExternalChanges: ignoreExternalChanges,
			prefix: prefix,
			ignoredKeyPathsForExternalUpdates: ignoredKeyPathsForExternalUpdates
		)

		self.keychain = keychain
	}
}

public extension TorrentPreferences {
	enum Error: VisualError, Identifiable {
		case keychain(KeychainError)

		public var id: Self { self }

		public var title: String {
			switch self {
			case let .keychain(error):
				error.title
			}
		}

		public var systemName: String {
			switch self {
			case let .keychain(error):
				error.systemName
			}
		}

		public var subtitle: String {
			switch self {
			case let .keychain(error):
				error.subtitle
			}
		}
	}
}

public extension TorrentPreferences {
	func getSelectedServer() throws(Error) -> TorrentServer? {
		let servers = servers
		let selectedID = selectedServerID
		guard let server = servers.first(where: { $0.id == selectedID }) ?? servers.first else { return nil }
		return try loadCredentials(for: server)
	}

	func getServers() throws(Error) -> [TorrentServer] {
		try servers.map(loadCredentials)
	}

	func loadCredentials(for server: TorrentServer) throws(Error) -> TorrentServer {
		var server = server
		do {
			server.keychainData = try keychain.data(for: .server(server))
		} catch {
			throw .keychain(error)
		}
		return server
	}

	func addOrUpdate(server: TorrentServer) throws(Error) {
		var metadata = server
		metadata.keychainData = nil
		if let data = server.keychainData {
			do {
				try keychain.set(data, for: .server(server))
			} catch {
				throw .keychain(error)
			}
		}

		if let index = servers.firstIndex(where: { $0.id == server.id }) {
			servers[index] = metadata
		} else {
			servers.append(metadata)
		}
	}

	func remove(server: TorrentServer) throws(Error) {
		do {
			try keychain.removeData(for: .server(server))
		} catch {
			throw .keychain(error)
		}
		servers.removeAll { $0.id == server.id }
		if selectedServerID == server.id { selectedServerID = nil }
	}

	func removeServers() throws(Error) {
		do {
			try keychain.removeData(for: .servers)
		} catch {
			throw .keychain(error)
		}
		servers = []
		selectedServerID = nil
	}

	func reset() throws(Error) {
		try removeServers()
		autoRefreshInterval = 2
		automaticallyLookForMagnetLinks = false
		sortOption = .init(property: .dateAdded)
		filterOptions = .init()
	}
}

public extension KeychainQuery {
	static var servers: Self {
		.init(class: kSecClassGenericPassword as String, service: "servers")
	}

	static func server(_ server: TorrentServer) -> Self {
		.init(class: kSecClassGenericPassword as String, service: "servers", account: server.id)
	}
}
