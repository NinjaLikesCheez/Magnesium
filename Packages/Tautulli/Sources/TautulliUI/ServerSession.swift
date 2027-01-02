import Common
import Foundation
import Observation
import Security
import TautulliAPI

@MainActor
final class ServerDirectory {
	private let store: any Keychain
	private var sessions: [UUID: ServerSession] = [:]

	init(store: any Keychain = SystemKeychain()) {
		self.store = store
	}

	func session(_ id: UUID) -> ServerSession {
		if let existing = sessions[id] { return existing }
		let session = ServerSession(id: id, store: store)
		sessions[id] = session
		return session
	}

	func remove(_ id: UUID) throws {
		try store.removeData(for: ServerSession.query(id))
		sessions.removeValue(forKey: id)?.invalidate()
	}
}

@MainActor @Observable
final class ServerOperations {
	struct Backup {
		let id = UUID()
		var pending = true
	}
	var backups: [AdministrationAction: Backup] = [:]
	var exportReservation: UUID?
	var submitting = false
}

@MainActor @Observable
final class ServerSession {
	let operations = ServerOperations()
	enum Configuration: Codable {
		case demo
		case server(Connection)
		case paired(active: Connection, alternate: Connection, identity: String)

		func validate() throws {
			guard case .paired(let active, let alternate, let identity) = self else { return }
			guard active.isHTTPS, alternate.isHTTPS, active.address != alternate.address,
				!identity.isEmpty, identity.utf8.allSatisfy({ (33...126).contains($0) })
			else { throw TautulliError.invalidConnection }
		}
	}

	let id: UUID
	private(set) var feed = ActivityFeed()
	private(set) var generation = UUID()
	private(set) var client: TautulliClient?
	private(set) var connection: Connection?
	private(set) var alternate: Connection?
	private(set) var endpointIdentity: String?
	private(set) var isDemo = false
	private(set) var storageProblem: Problem?
	var isConfigured: Bool { isDemo || client != nil }
	private let store: any Keychain
	private var removed = false

	init(id: UUID, store: any Keychain) {
		self.id = id
		self.store = store
		restore()
	}

	fileprivate static func query(_ id: UUID) -> KeychainQuery {
		KeychainQuery(
			class: kSecClassGenericPassword as String, service: "Magnesium.Tautulli", account: id.uuidString,
			accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
		)
	}

	func restore() {
		guard !removed else { return }
		do {
			let data = try store.data(for: Self.query(id))
			let saved = try data.map { try JSONDecoder().decode(Configuration.self, from: $0) }
			try saved?.validate()
			if case .server(let value) = saved {
				let validated = try Connection(address: value.address, apiKey: value.apiKey, headers: value.headers)
				apply(.server(validated))
			} else {
				apply(saved)
			}
		} catch {
			apply(nil)
			storageProblem = .storage
		}
	}

	func save(_ value: Configuration, generation: UUID) throws {
		guard !removed, generation == self.generation, storageProblem == nil else { throw Problem.storage }
		try value.validate()
		if case .server(let replacement) = value, connection?.isHTTPS == true, !replacement.isHTTPS {
			throw TautulliError.invalidConnection
		}
		try store.set(JSONEncoder().encode(value), for: Self.query(id))
		apply(value)
	}

	fileprivate func invalidate() {
		removed = true
		apply(nil)
	}

	private func apply(_ value: Configuration?) {
		feed = ActivityFeed()
		generation = UUID()
		storageProblem = nil
		alternate = nil
		endpointIdentity = nil
		switch value {
		case .paired(let active, let other, let identity):
			connection = active
			alternate = other
			endpointIdentity = identity
		case .server(let server): connection = server
		case .demo, nil: connection = nil
		}
		client = connection.map { TautulliClient(connection: $0) }
		if case .demo = value { isDemo = true } else { isDemo = false }
	}
}
