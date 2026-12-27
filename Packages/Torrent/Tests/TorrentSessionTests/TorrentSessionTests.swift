import Combine
import Common
import Foundation
import Security
import Testing
import TorrentCore
import TorrentPreferences

@testable import TorrentSession
@testable import TorrentTestSupport

@Suite("TorrentSession Tests")
@MainActor
class TorrentSessionTests {

	// MARK: - Test Setup
	private let suiteName: String
	private let testDefaults: UserDefaults
	private let preferences: TorrentPreferences
	private let session: TorrentSession

	init() {
		suiteName = "test-\(UUID().uuidString)"
		testDefaults = UserDefaults(suiteName: suiteName)!
		preferences = TorrentPreferences(userDefaults: testDefaults, keychain: InMemoryKeychain())
		session = .init(preferences)
	}

	deinit {
		UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
	}

	// MARK: - Initialization Tests

	@Test("TorrentSession initializes with no server when preferences are empty")
	func sessionInitializesWithNoServerWhenPreferencesAreEmpty() {
		// Assert
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	@Test("TorrentSession initializes with selected server from preferences")
	func sessionInitializesWithSelectedServerFromPreferences() throws {
		// Arrange - Set up server in preferences first
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)
		try preferences.addOrUpdate(server: server)
		preferences.selectedServerID = server.id

		// Act - Create new session
		let session = TorrentSession(preferences)

		// Assert
		#expect(session.server?.name == "Test Server")
	}

	// MARK: - Server Setting Tests

	private let serverSettingsData = Data(#"{ "url": "http://localhost:8112" }"#.utf8)
	private let keychainData = Data(#"{ "password": "test" }"#.utf8)

	@Test("Set server updates server property")
	func setServerUpdatesServerProperty() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)

		// Act
		try session.setServer(server)

		// Assert
		#expect(session.server?.name == "Test Server")
		#expect(session.server?.type == .deluge)
		#expect(session.server?.data == serverSettingsData)
		#expect(session.server?.keychainData == keychainData)
	}

	@Test("Set server updates selected server ID in preferences")
	func setServerUpdatesSelectedServerIDInPreferences() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)

		// Act
		try session.setServer(server)

		// Assert
		#expect(preferences.selectedServerID == server.id)
	}

	@Test("Set server with nil clears server")
	func setServerWithNilClearsServer() throws {
		// Arrange - First set a server
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)
		try session.setServer(server)

		// Act
		session.reset()

		// Assert
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	// MARK: - Action Implementation Creation Tests

	@Test("Client creation for Deluge server with valid data")
	func clientCreationForDelugeServerWithValidData() throws {
		// Arrange
		let serverSettings = DelugeServerSettings(url: URL(string: "http://localhost:58846")!)
		let keychainData = DelugeKeychainData(password: "test-password", basicAuthentication: nil)

		let encoder = JSONEncoder()
		let serverData = try encoder.encode(serverSettings)
		let keychainDataEncoded = try encoder.encode(keychainData)

		let server = TestDataFactory.createServer(
			name: "Deluge Server",
			type: .deluge,
			data: serverData,
			keychainData: keychainDataEncoded
		)

		// Act
		try session.setServer(server)

		// Assert
		#expect(!(session.client is NullTorrentClient))
	}

	@Test("Client creation throws error for missing keychain data")
	func clientCreationThrowsErrorForMissingKeychainData() throws {
		// Arrange
		let serverSettings = DelugeServerSettings(url: URL(string: "http://localhost:58846")!)
		let encoder = JSONEncoder()
		let serverData = try encoder.encode(serverSettings)

		let server = TestDataFactory.createServer(
			name: "Deluge Server",
			type: .deluge,
			data: serverData,
			keychainData: nil  // Missing keychain data
		)

		// Act & Assert
		let error = #expect(throws: TorrentSession.Error.self) {
			try session.setServer(server)
		}

		if case .missingKeychainData(let errorServer) = error {
			#expect(errorServer.name == "Deluge Server")
		} else {
			Issue.record("Expected missingKeychainData error")
		}
	}

	@Test("Client creation throws error for invalid server data")
	func clientCreationThrowsErrorForInvalidServerData() throws {
		// Arrange
		let invalidServerData = Data("invalid json".utf8)
		let keychainData = DelugeKeychainData(password: "test-password", basicAuthentication: nil)

		let encoder = JSONEncoder()
		let keychainDataEncoded = try encoder.encode(keychainData)

		let server = TestDataFactory.createServer(
			name: "Deluge Server",
			type: .deluge,
			data: invalidServerData,
			keychainData: keychainDataEncoded
		)

		// Act & Assert
		let error = #expect(throws: TorrentSession.Error.self) {
			try session.setServer(server)
		}

		if case .decodingFailed = error {
			// Expected error type
		} else {
			Issue.record("Expected decodingFailed error")
		}
	}

	@Test("Client creation throws error for invalid keychain data")
	func clientCreationThrowsErrorForInvalidKeychainData() throws {
		// Arrange
		let serverSettings = DelugeServerSettings(url: URL(string: "http://localhost:58846")!)
		let encoder = JSONEncoder()
		let serverData = try encoder.encode(serverSettings)
		let invalidKeychainData = Data("invalid json".utf8)

		let server = TestDataFactory.createServer(
			name: "Deluge Server",
			type: .deluge,
			data: serverData,
			keychainData: invalidKeychainData
		)

		// Act & Assert
		let error = #expect(throws: TorrentSession.Error.self) {
			try session.setServer(server)
		}
		if case .decodingFailed = error {
			// Expected error type
		} else {
			Issue.record("Expected decodingFailed error")
		}
	}

	@Test("Client creation throws not implemented for QBittorrent")
	func clientCreationThrowsNotImplementedForQBittorrent() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "QBittorrent Server",
			type: .qbittorrent,
			data: Data(),
			keychainData: Data()
		)

		// Act & Assert
		let error = #expect(throws: TorrentSession.Error.self) {
			try session.setServer(server)
		}
		if case .notImplemented = error {
			// Expected error type
		} else {
			Issue.record("Expected notImplemented error")
		}
	}

	// MARK: - Server Switching Tests

	@Test("Server switching updates client")
	func serverSwitchingUpdatesClient() throws {
		// Arrange
		let server1 = TestDataFactory.createServer(
			name: "Server 1", type: .deluge, data: serverSettingsData, keychainData: keychainData)
		let server2 = TestDataFactory.createServer(
			name: "Server 2", type: .deluge, data: serverSettingsData, keychainData: keychainData)

		// Act - Set first server
		try session.setServer(server1)
		let firstClient = session.client

		// Act - Switch to second server
		try session.setServer(server2)
		let secondClient = session.client

		// Assert
		#expect(session.server?.name == "Server 2")
		#expect(preferences.selectedServerID == server2.id)
		// The clients should be different instances
		#expect(!(firstClient === secondClient))
	}

	@Test("Server switching from valid server to nil resets to null implementation")
	func serverSwitchingFromValidServerToNilResetsToNullImplementation() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)
		try session.setServer(server)

		// Act
		session.reset()

		// Assert
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	// MARK: - Reset Functionality Tests

	@Test("Reset clears server and resets client")
	func resetClearsServerAndResetsClient() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)
		try session.setServer(server)

		// Act
		session.reset()

		// Assert
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	@Test("Reset works when no server is set")
	func resetWorksWhenNoServerIsSet() {
		// Act - Reset when no server is set
		session.reset()

		// Assert
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	// MARK: - Error Handling Tests

	@Test("Set server handles missing keychain data gracefully")
	func setServerHandlesMissingKeychainDataGracefully() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "Deluge Server",
			type: .deluge,
			data: serverSettingsData,
			keychainData: nil
		)

		// Act & Assert
		let error = #expect(throws: TorrentSession.Error.self) {
			try session.setServer(server)
		}

		if case .missingKeychainData(let errorServer) = error {
			#expect(errorServer.name == "Deluge Server")
		} else {
			Issue.record("Expected missingKeychainData error")
		}

		// Verify session state remains unchanged
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	@Test("Set server handles decoding failures gracefully")
	func setServerHandlesDecodingFailuresGracefully() throws {
		// Arrange
		let invalidServerData = Data(#"invalid json"#.utf8)

		let server = TestDataFactory.createServer(
			name: "Deluge Server",
			type: .deluge,
			data: invalidServerData,
			keychainData: keychainData
		)

		// Act & Assert
		let error = #expect(throws: TorrentSession.Error.self) {
			try session.setServer(server)
		}

		if case .decodingFailed = error {
			// Expected error type
		} else {
			Issue.record("Expected decodingFailed error")
		}

		// Verify session state remains unchanged
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
	}

	// MARK: - Edge Cases Tests

	@Test("Multiple consecutive server sets work correctly")
	func multipleConsecutiveServerSetsWorkCorrectly() throws {
		// Arrange
		let servers = [
			TestDataFactory.createServer(
				name: "Server 1", type: .deluge, data: serverSettingsData, keychainData: keychainData),
			TestDataFactory.createServer(
				name: "Server 2", type: .deluge, data: serverSettingsData, keychainData: keychainData),
			TestDataFactory.createServer(
				name: "Server 3", type: .deluge, data: serverSettingsData, keychainData: keychainData),
		]

		// Act & Assert
		for server in servers {
			try session.setServer(server)
			#expect(session.server?.name == server.name)
			#expect(preferences.selectedServerID == server.id)
		}

		// Final state should be the last server
		#expect(session.server?.name == "Server 3")
	}

	@Test("Set server with same server multiple times")
	func setServerWithSameServerMultipleTimes() throws {
		// Arrange
		let server = TestDataFactory.createServer(
			name: "Test Server", type: .deluge, data: serverSettingsData, keychainData: keychainData)

		// Act - Set same server multiple times
		try session.setServer(server)
		let firstClient = session.client

		try session.setServer(server)
		let secondClient = session.client

		try session.setServer(server)
		let thirdClient = session.client

		// Assert
		#expect(session.server?.name == "Test Server")
		#expect(preferences.selectedServerID == server.id)

		// Each call should create a new client
		#expect(!(firstClient === secondClient))
		#expect(!(secondClient === thirdClient))
	}

	// MARK: - NullTorrentClient Tests

	@Test("NullTorrentClient throws errors for all methods")
	func nullTorrentClientThrowsErrorsForAllMethods() async {
		let nullClient = NullTorrentClient()
		let testTorrent = TestDataFactory.createStandardTorrent()
		let testLabel = TestDataFactory.createStandardLabel()

		func expectNullImplementation(_ operation: () async throws -> Void) async {
			do {
				try await operation()
				Issue.record("Expected TorrentClientError.nullImplementation to be thrown")
			} catch let error as TorrentClientError {
				guard case .nullImplementation = error else {
					Issue.record("Expected TorrentClientError.nullImplementation, got \(error)")
					return
				}
			} catch {
				Issue.record("Expected TorrentClientError.nullImplementation, got \(error)")
			}
		}

		// Test all methods throw nullImplementation
		await expectNullImplementation { _ = try await nullClient.refresh() }
		await expectNullImplementation { _ = try await nullClient.refreshFiles(testTorrent) }
		await expectNullImplementation { try await nullClient.add(.web(URL(string: "https://example.com")!)) }
		await expectNullImplementation { _ = try await nullClient.paths(testTorrent) }
		await expectNullImplementation { try await nullClient.pause([testTorrent]) }
		await expectNullImplementation { try await nullClient.resume([testTorrent]) }
		await expectNullImplementation { try await nullClient.remove([testTorrent], false) }
		await expectNullImplementation { try await nullClient.verify([testTorrent]) }
		await expectNullImplementation { try await nullClient.setLabel(testLabel, [testTorrent]) }
		await expectNullImplementation { try await nullClient.updateTrackers([testTorrent]) }
		await expectNullImplementation { try await nullClient.moveDownloadFolder("/test/path", [testTorrent]) }
	}
}

@Suite("Session restoration")
@MainActor
final class SessionRestorationTests {
	private let suiteName = "test-\(UUID().uuidString)"
	private let keychain = LockableKeychain()
	private let preferences: TorrentPreferences
	private let servers = TestDataFactory.createMultipleServers(count: 2)

	init() throws {
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		preferences = TorrentPreferences(userDefaults: defaults, keychain: keychain)
		for server in servers {
			try preferences.addOrUpdate(server: server)
		}
		preferences.selectedServerID = servers[1].id
		keychain.reads = []
	}

	deinit {
		UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
	}

	@Test("A locked Keychain at launch preserves the selected server")
	func lockedKeychainPreservesSelection() async throws {
		keychain.readErrors = [.system(errSecInteractionNotAllowed)]
		let session = TorrentSession(preferences)

		#expect(session.needsRestoration)
		#expect(session.server == nil)
		#expect(session.client is NullTorrentClient)
		#expect(preferences.selectedServerID == servers[1].id)

		try await session.restoreIfNeeded { true }
		#expect(!session.needsRestoration)
		#expect(session.server == servers[1])
		#expect(!(session.client is NullTorrentClient))
	}

	@Test("Prewarming defers reads until unlock and later activations keep the live client")
	func deferredRestoration() async throws {
		let session = TorrentSession(deferredRestoration: preferences)
		try await session.restoreIfNeeded { false }
		#expect(session.needsRestoration)
		#expect(keychain.reads.isEmpty)

		try await session.restoreIfNeeded { true }
		let client = session.client
		try await session.restoreIfNeeded { true }
		#expect(session.server == servers[1])
		#expect(session.client === client)
		#expect(keychain.reads == [.server(servers[1])])
	}

	@Test("A temporary failure after unlock is retried", arguments: [errSecInteractionNotAllowed, errSecNotAvailable])
	func temporaryFailure(status: OSStatus) async throws {
		let session = TorrentSession(deferredRestoration: preferences)
		keychain.readErrors = [.system(status)]
		try await session.restoreIfNeeded { true }
		#expect(session.server == servers[1])
		#expect(keychain.reads.count == 2)
	}

	@Test("Persistent failures allow a manual retry without clearing the selection")
	func persistentFailure() async throws {
		let session = TorrentSession(deferredRestoration: preferences)
		keychain.readErrors = Array(repeating: .system(errSecNotAvailable), count: 3)
		await #expect(throws: TorrentPreferences.Error.keychain(.system(errSecNotAvailable))) {
			try await session.restoreIfNeeded { true }
		}
		#expect(keychain.reads.count == 3)
		#expect(session.needsRestoration)
		#expect(preferences.selectedServerID == servers[1].id)
		try await session.restoreIfNeeded { true }
		#expect(session.server == servers[1])
	}

	@Test("Other Keychain errors surface immediately without resetting the selection")
	func nonTransientFailure() async {
		let session = TorrentSession(deferredRestoration: preferences)
		keychain.readErrors = [.unknown]
		await #expect(throws: TorrentPreferences.Error.keychain(.unknown)) {
			try await session.restoreIfNeeded { true }
		}
		#expect(keychain.reads.count == 1)
		#expect(session.needsRestoration)
		#expect(preferences.selectedServerID == servers[1].id)
	}

	@Test("A genuinely missing credential does not wait for unlock")
	func missingCredential() async throws {
		keychain.removeData(for: .server(servers[1]))
		let session = TorrentSession(deferredRestoration: preferences)
		try await session.restoreIfNeeded { true }
		#expect(!session.needsRestoration)
		#expect(session.server == nil)
		#expect(keychain.reads == [.server(servers[1])])
	}

	@Test func failedWritePreservesOriginalCredentials() throws {
		var replacement = servers[1]
		replacement.name = "Renamed"
		replacement.keychainData = Data([1])
		keychain.failWrites = true
		#expect(throws: TorrentPreferences.Error.keychain(.unknown)) {
			try preferences.addOrUpdate(server: replacement)
		}
		#expect(try preferences.getSelectedServer() == servers[1])
	}

	@Test("An explicit reset cancels pending restoration")
	func resetWhileLocked() async throws {
		let session = TorrentSession(deferredRestoration: preferences)
		session.reset()
		try await session.restoreIfNeeded { true }
		#expect(!session.needsRestoration)
		#expect(session.server == nil)
		#expect(preferences.selectedServerID == nil)
		#expect(keychain.reads.isEmpty)
	}

	@Test("No saved servers completes restoration for onboarding")
	func noServers() async throws {
		try preferences.removeServers()
		let session = TorrentSession(deferredRestoration: preferences)
		try await session.restoreIfNeeded { true }
		#expect(!session.needsRestoration)
		#expect(session.server == nil)
		#expect(keychain.reads.isEmpty)
	}
}

private final class LockableKeychain: Keychain {
	private let storage = InMemoryKeychain()
	var reads: [KeychainQuery] = []
	var readErrors: [KeychainError] = []
	var changePublisher: AnyPublisher<KeychainChange, Never> { storage.changePublisher }

	func data(for query: KeychainQuery) throws(KeychainError) -> Data? {
		reads.append(query)
		if !readErrors.isEmpty { throw readErrors.removeFirst() }
		return storage.data(for: query)
	}

	var failWrites = false

	func set(_ data: Data, for query: KeychainQuery) throws(KeychainError) {
		if failWrites { throw .unknown }
		storage.set(data, for: query)
	}

	func removeData(for query: KeychainQuery) {
		storage.removeData(for: query)
	}
}
