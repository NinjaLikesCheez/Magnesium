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
final class ServerSession {
	enum Configuration: Codable {
		case demo
		case server(Connection)
	}

	let id: UUID
	private(set) var feed = ActivityFeed()
	private(set) var generation = UUID()
	private(set) var client: TautulliClient?
	private(set) var connection: Connection?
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
		if case .server(let server) = value {
			connection = server
			client = TautulliClient(connection: server)
		} else {
			connection = nil
			client = nil
		}
		if case .demo = value { isDemo = true } else { isDemo = false }
	}
}
