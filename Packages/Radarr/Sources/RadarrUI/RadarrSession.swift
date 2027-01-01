import Common
import Foundation
import Observation
import RadarrAPI
import Security

// A single Keychain update commits the address, credential and cache namespace together.
private struct Connection: Codable, Sendable, CustomStringConvertible {
	let address: String
	let secret: String
	let generation: UUID
	var description: String { "Radarr connection (redacted)" }
}

@Observable @MainActor final class RadarrSession {
	let installationID: UUID
	private let store: any Keychain
	private let transport: (any RadarrTransport)?
	private let updateSleep: RadarrUpdates.Sleep
	@ObservationIgnored private(set) lazy var updates = RadarrUpdates(session: self, sleep: updateSleep)
	private var connection: Connection?
	private(set) var generation = UUID()
	private(set) var covers: MovieCovers?
	// Retain unresolved additions across navigation, never across connection replacements.
	enum Addition { case submitting, uncertain }
	var adminWrite: UUID?
	private(set) var administrationSync = AdministrationSync()
	private(set) var restoreID: UUID?
	private var restoreRevision = UUID()
	@ObservationIgnored private var dispatchedWrites = Set<UUID>()
	var canAcknowledgeRestore: Bool { dispatchedWrites.isEmpty }

	func finishRestore(_ id: UUID) {
		guard restoreID == id, adminWrite == id else { return }
		restoreID = nil
	}

	@ObservationIgnored private(set) lazy var backupRecovery = BackupRecovery.Model(session: self)
	@ObservationIgnored private(set) lazy var mappings = MappingModel(session: self)
	var additions = MovieReservations()
	var libraryImports: [Data: Int] = [:]
	var exclusions = MovieReservations()
	private(set) var historyChanges = HistoryChanges()
	private(set) var grabs = ReleaseGrabs()
	private(set) var blocklistChanges = BlocklistChanges()
	@ObservationIgnored private(set) lazy var commands = CommandJobs(session: self)
	struct ActivityRevision: Equatable {
		let queue: UUID
		let movie: UUID
		let commands: UUID
		let localActivity: UUID
	}
	private var queueRevision = UUID()
	private var movieRevision = UUID()
	private(set) var tagRevision = UUID()
	private(set) var qualityRevision = UUID()
	private(set) var formatRevision = UUID()
	@ObservationIgnored private(set) lazy var customFormats = CustomFormats.Model(session: self)
	@ObservationIgnored private(set) lazy var qualitySizes = QualitySizes.Model(session: self)
	@ObservationIgnored private(set) lazy var tagManager = TagManager.Model(session: self)
	private var collectionRevision = UUID()

	// Collection policy events must not revoke unrelated movie or queue writes.
	struct CollectionActivity: Equatable, Sendable {
		let shared: ActivityRevision
		let collection: UUID
	}
	var collectionActivity: CollectionActivity {
		CollectionActivity(shared: activityRevision, collection: collectionRevision)
	}

	var activityRevision: ActivityRevision {
		ActivityRevision(
			queue: queueRevision, movie: movieRevision, commands: commands.refreshID,
			localActivity: historyChanges.activityRevision
		)
	}

	func recordActivity(_ event: RadarrEvent) {
		if event == .formatPolicy || event == .connected { formatRevision = UUID() }
		if event == .qualityDefinition || event == .connected { qualityRevision = UUID() }
		if event == .tag || event == .connected || event == .movie { tagRevision = UUID() }
		if event == .queue || event == .connected { queueRevision = UUID() }
		if event == .movie || event == .connected { movieRevision = UUID() }
		if event == .collection { collectionRevision = UUID() }
	}

	@ObservationIgnored private(set) lazy var collections = CollectionsScreen.Model(session: self)
	@ObservationIgnored private(set) lazy var rootFolders = RootFolders.Model(session: self)
	@ObservationIgnored private(set) lazy var edits = MovieEdits(session: self)
	private enum Storage { case ready, locked, malformed, removalFailed, removed }
	private var storage = Storage.locked
	var locked: Bool { storage == .locked || storage == .removalFailed }
	var malformed: Bool { storage == .malformed }
	fileprivate var canVerify: Bool { storage == .ready }
	@ObservationIgnored private var cancellations: [UUID: () -> Void] = [:]

	var isConfigured: Bool { connection != nil }
	var address: String { connection?.address ?? "" }

	init(
		installationID: UUID, store: any Keychain = SystemKeychain(), transport: (any RadarrTransport)? = nil,
		updateSleep: @escaping RadarrUpdates.Sleep = { try await Task.sleep(for: $0) }
	) {
		self.updateSleep = updateSleep
		self.installationID = installationID
		self.store = store
		self.transport = transport
		restore()
	}

	static func preferenceKey(_ name: String, installationID: UUID) -> String {
		"Radarr.\(installationID.uuidString).\(name)"
	}

	private static func query(_ id: UUID) -> KeychainQuery {
		KeychainQuery(class: kSecClassGenericPassword as String, service: "Magnesium.Radarr", account: id.uuidString)
	}

	func restore() {
		guard locked else { return }
		do {
			if let data = try store.data(for: Self.query(installationID)) {
				guard let record = try? PropertyListDecoder().decode(Connection.self, from: data) else {
					storage = .malformed
					return
				}
				connection = record
				// A failed removal must never reauthorize clients from the previous generation.
				if storage != .removalFailed { generation = record.generation }
				covers = MovieCovers(session: self)
			}
			storage = .ready
		} catch { return }  // Keep the retry state, including any previous removal failure.
	}

	/// Host cleanup can run even when the installation has never been opened.
	static func removeCredentials(installationID: UUID, store: any Keychain) throws {
		try store.removeData(for: query(installationID))
	}

	fileprivate func replace(with record: Connection?) throws {
		if let record {
			try store.set(PropertyListEncoder().encode(record), for: Self.query(installationID))
		} else {
			try Self.removeCredentials(installationID: installationID, store: store)
		}
		apply(record)
	}

	func invalidateForRemoval(removed: Bool) {
		apply(nil, storage: removed ? .removed : .removalFailed)
	}

	private func apply(_ record: Connection?, storage: Storage = .ready) {
		updates.invalidate()
		updates = RadarrUpdates(session: self, sleep: updateSleep)
		// Repairing access may change both the key and URL of this installation.
		// Transfer only the restore barrier, never credentials, archives or old approvals.
		if record == nil { restoreID = nil }
		adminWrite = restoreID
		if record == nil || connection?.address != record?.address { administrationSync = AdministrationSync() }
		mappings = MappingModel(session: self)
		additions.removeAll()
		libraryImports.removeAll()
		collections.invalidate()
		collections = CollectionsScreen.Model(session: self)
		exclusions.removeAll()
		rootFolders.invalidate()
		rootFolders = RootFolders.Model(session: self)
		commands.invalidate()
		historyChanges = HistoryChanges()
		grabs = ReleaseGrabs()
		blocklistChanges = BlocklistChanges()
		commands = CommandJobs(session: self)
		edits = MovieEdits(session: self)
		self.storage = storage
		for cancel in cancellations.values { cancel() }
		cancellations.removeAll()
		connection = record
		generation = record?.generation ?? UUID()
		backupRecovery = BackupRecovery.Model(session: self)
		tagManager = TagManager.Model(session: self)
		qualitySizes = QualitySizes.Model(session: self)
		customFormats = CustomFormats.Model(session: self)
		if let cache = covers?.cache { Task { await cache.removeAll() } }
		covers = record == nil ? nil : MovieCovers(session: self)
	}

	/// Only reuse a saved key at its original endpoint. Never copy it into editable form state.
	fileprivate func candidate(address: String, secret: String) throws -> Connection {
		if secret.isEmpty {
			guard let connection, connection.address == address else { throw RadarrError.invalidKey }
			return Connection(address: address, secret: connection.secret, generation: UUID())
		}
		return Connection(address: address, secret: secret, generation: UUID())
	}

	/// GET requests only. Even read-only POSTs (such as manual import reprocessing)
	/// must use withMutation so the restore barrier is checked at dispatch.
	func withClient<Value: Sendable>(
		_ operation: @escaping @Sendable (RadarrClient) async throws -> Value
	) async throws -> Value {
		guard let connection else { throw RadarrError.invalidKey }
		return try await perform(connection, operation)
	}

	func withRestore(_ id: UUID, _ operation: @escaping @Sendable (RadarrClient) async throws -> Void) async throws {
		guard let connection, adminWrite == id, restoreID == nil else { throw CancellationError() }
		try await perform(connection, authorizeWrite: { [weak self] in
			guard let self, self.adminWrite == id, self.dispatchedWrites.isEmpty else { return false }
			self.restoreID = id
			self.restoreRevision = UUID()
			return true
		}, operation)
	}

	@ObservationIgnored var mutationCredentialWait: (@Sendable () async -> Void)?

	/// Preserve accepted or uncertain writes even if the initiating view disappeared.
	func withMutation<Value: Sendable>(
		activity: ActivityRevision? = nil, isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
		_ operation: @escaping @Sendable (RadarrClient) async throws -> Value
	) async throws -> Value {
		guard let connection else { throw RadarrError.invalidKey }
		guard restoreID == nil else { throw CancellationError() }
		return try await perform(connection, authorizeWrite: { [weak self] in
			guard let self, isCurrent() else { return false }
			return activity == nil || activity == self.activityRevision
		}, operation)
	}

	fileprivate func perform<Value: Sendable>(
		_ record: Connection, authorizeWrite: (@MainActor @Sendable () -> Bool)? = nil,
		_ operation: @escaping @Sendable (RadarrClient) async throws -> Value
	) async throws -> Value {
		try Task.checkCancellation()
		guard let url = URL(string: record.address, encodingInvalidCharacters: false) else { throw RadarrError.invalidURL }
		let revision = generation
		let wait = authorizeWrite == nil ? nil : mutationCredentialWait
		var client = try RadarrClient(
			baseURL: url,
			apiKey: { [weak self] in
				await wait?()
				guard await self?.generation == revision else { throw CancellationError() }
				return record.secret
			}, transport: transport)
		let id = UUID()
		let beforeRestore = restoreRevision
		client.authorizeWrite = { [weak self] in
			// Check after credentials, on the same actor turn as transport dispatch.
			guard let self, self.generation == revision, self.restoreID == nil,
				self.restoreRevision == beforeRestore, authorizeWrite?() == true else { return false }
			self.dispatchedWrites.insert(id)
			return true
		}
		defer { dispatchedWrites.remove(id) }
		let task = Task { [client] in try await operation(client) }
		cancellations[id] = { task.cancel() }
		defer { cancellations[id] = nil }
		let result = await withTaskCancellationHandler {
			await task.result
		} onCancel: {
			task.cancel()
		}
		guard revision == generation else {
			if dispatchedWrites.contains(id) { throw RadarrWriteError.uncertain }
			throw CancellationError()
		}
		if authorizeWrite == nil { try Task.checkCancellation() }
		return try result.get()
	}
}

extension ConnectionForm {
	@Observable @MainActor final class Model {
		let session: RadarrSession
		var address: String { didSet { invalidate() } }
		var secret = "" { didSet { invalidate() } }
		var problem: Problem?
		private(set) var version: String?
		private(set) var attempt: UUID?
		private var verified: Connection?
		private var revision: UUID

		init(session: RadarrSession) {
			self.session = session
			address = session.address
			revision = session.generation
		}

		func invalidate() {
			verified = nil
			version = nil
			attempt = nil
			problem = nil
		}

		func beginTest() {
			invalidate()
			guard session.canVerify, revision == session.generation else { return }
			attempt = UUID()
		}

		func test(_ token: UUID) async {
			guard attempt == token else { return }
			defer { if attempt == token { attempt = nil } }
			guard !Task.isCancelled, revision == session.generation else { return }
			do {
				let candidate = try session.candidate(address: address, secret: secret)
				let status = try await session.perform(candidate) { try await $0.systemStatus() }
				guard attempt == token, !Task.isCancelled, revision == session.generation else { return }
				guard status.appName == "Radarr" else {
					problem = .service
					return
				}
				// Only display a numeric Radarr build, never untrusted status text.
				guard status.supportedBuild else {
					problem = .unsupported
					return
				}
				verified = candidate
				version = status.version
			} catch {
				guard attempt == token, !Task.isCancelled, revision == session.generation else { return }
				problem = error is CancellationError ? .offline : Problem(error)
			}
		}

		func save() -> Bool {
			guard let verified else { return false }
			return commit(verified)
		}

		func forget() -> Bool {
			guard session.isConfigured || session.malformed else { return false }
			return commit(nil)
		}

		private func commit(_ record: Connection?) -> Bool {
			guard session.canVerify || (session.malformed && record == nil), revision == session.generation else {
				return false
			}
			do {
				try session.replace(with: record)
				revision = session.generation
				address = session.address
				secret = ""
				return true
			} catch {
				problem = .storage
				return false
			}
		}
	}
}
