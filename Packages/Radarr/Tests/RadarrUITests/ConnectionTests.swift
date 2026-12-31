import Combine
import Common
import Foundation
import RadarrAPI
import Security
import Testing

@testable import RadarrUI

extension ConnectionForm.Model {
	func test() async {
		beginTest()
		if let attempt { await test(attempt) }
	}
}

struct Probe: RadarrTransport {
	var name = "Radarr"
	var version = "7.1.2.11103"
	var status = 200
	var expectedKey: String?
	var basePath = "/movies"

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(url.path == basePath + "/api/v3/system/status")
		if let expectedKey, request.value(forHTTPHeaderField: "X-Api-Key") != expectedKey {
			Issue.record("Incorrect installation credential")
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		let body = #"{"appName":"\#(name)","version":"\#(version)"}"#
		return (Data(body.utf8), response)
	}
}

private struct SuspendedProbe: RadarrTransport {
	let started: AsyncStream<CheckedContinuation<Void, Never>>.Continuation
	var failure: (any Error)?

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		await withCheckedContinuation { continuation in
			started.yield(continuation)
		}
		if let failure { throw failure }
		return try await Probe().send(request)
	}
}

final class VaultDouble: Keychain {
	let memory = InMemoryKeychain()
	private(set) var reads = 0
	var locked = false
	var changePublisher: AnyPublisher<KeychainChange, Never> { memory.changePublisher }

	func data(for query: KeychainQuery) throws(KeychainError) -> Data? {
		reads += 1
		guard !locked else { throw .unknown }
		return memory.data(for: query)
	}

	func set(_ data: Data, for query: KeychainQuery) throws(KeychainError) {
		guard !locked else { throw .unknown }
		memory.set(data, for: query)
	}

	func removeData(for query: KeychainQuery) throws(KeychainError) {
		guard !locked else { throw .unknown }
		memory.removeData(for: query)
	}
}

@Suite @MainActor struct ConnectionTests {
	private let store = InMemoryKeychain()
	private let address = "https://server.invalid/movies"

	@Test(arguments: [
		"5.1.2.3", "8.0.0.1", "", "7", "7..1.2", "7.0.0.private", "6.1.2", "6.1.2.3.4", "6..2.3",
		"6.1.2.", "6.1.2.beta", "6.1.2.٣", "6.1.2.12345678901", "06.1.2.3",
	])
	func rejectsUnsupportedOrMalformedVersion(_ version: String) async {
		let session = RadarrSession(installationID: UUID(), store: store, transport: Probe(version: version))
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		#expect(editor.problem == .unsupported)
		#expect(editor.version == nil)
		#expect(!editor.save())
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func wrongServiceCannotReplaceWorkingConnection(_ version: String) async {
		let id = UUID()
		let original = RadarrSession(installationID: id, store: store, transport: Probe())
		let first = ConnectionForm.Model(session: original)
		first.address = address
		first.secret = UUID().uuidString
		await first.test()
		#expect(first.save())
		let session = RadarrSession(
			installationID: id, store: store, transport: Probe(name: "Sonarr", version: version))
		let editor = ConnectionForm.Model(session: session)
		editor.secret = UUID().uuidString
		await editor.test()
		#expect(editor.problem == .service)
		#expect(editor.version == nil)
		#expect(!editor.save())
		#expect(session.generation == original.generation)
	}

	@Test func malformedRecordRequiresExplicitLocalReset() async throws {
		let vault = VaultDouble()
		let id = UUID()
		let query = KeychainQuery(
			class: kSecClassGenericPassword as String, service: "Magnesium.Radarr", account: id.uuidString)
		let bytes = Data([0, 1, 2])
		vault.memory.set(bytes, for: query)
		let session = RadarrSession(installationID: id, store: vault, transport: Probe())
		let editor = ConnectionForm.Model(session: session)
		#expect(!session.locked)
		#expect(!session.isConfigured)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		#expect(!editor.save())
		#expect(vault.memory.data(for: query) == bytes)
		vault.locked = true
		#expect(!editor.forget())
		#expect(editor.problem == .storage)
		vault.locked = false
		#expect(editor.forget())
		#expect(vault.memory.data(for: query) == nil)
		#expect(!editor.forget())
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		#expect(editor.save())
	}

	@Test func keychainFailurePreservesRecordUntilSuccessfulRepair() async {
		let vault = VaultDouble()
		let id = UUID()
		let session = RadarrSession(installationID: id, store: vault, transport: Probe())
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		#expect(editor.save())
		let original = session.generation
		editor.secret = UUID().uuidString
		await editor.test()
		vault.locked = true
		#expect(!editor.save())
		#expect(editor.problem == .storage)
		#expect(!editor.forget())
		#expect(session.generation == original)
		let restored = RadarrSession(installationID: id, store: vault, transport: Probe())
		#expect(restored.locked)
		vault.locked = false
		restored.restore()
		#expect(!restored.locked)
		#expect(restored.generation == original)
		#expect(editor.save())
		#expect(session.generation != original)
	}

	enum VerificationState: CaseIterable { case active, superseded, removed, cancelled }

	@Test(arguments: VerificationState.allCases, [URLError(.cancelled), CancellationError()] as [any Error])
	func transportCancellationOnlyReportsActiveVerification(state: VerificationState, failure: any Error) async throws {
		let (events, started) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		let probe = SuspendedProbe(started: started, failure: failure)
		let session = RadarrSession(installationID: UUID(), store: store, transport: probe)
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		let task = Task { await editor.test() }
		var iterator = events.makeAsyncIterator()
		let resume = try #require(await iterator.next())
		switch state {
		case .active: break
		case .superseded: editor.beginTest()
		case .removed: session.invalidateForRemoval(removed: true)
		case .cancelled: task.cancel()
		}
		let pending = state == .superseded ? editor.attempt : nil
		resume.resume()
		await task.value
		#expect(editor.attempt == pending)
		#expect(editor.problem == (state == .active ? .offline : nil))
		#expect(editor.version == nil)
		#expect(!editor.save())
	}

	@Test func cancelInvalidatesBeforeTransportReturnsSuccess() async throws {
		let (events, started) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		let session = RadarrSession(installationID: UUID(), store: store, transport: SuspendedProbe(started: started))
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		let task = Task { await editor.test() }
		var iterator = events.makeAsyncIterator()
		let resume = try #require(await iterator.next())
		// SwiftUI may not have cancelled the task yet. Let the successful response through.
		editor.invalidate()
		#expect(editor.attempt == nil)
		resume.resume()
		await task.value
		#expect(editor.problem == nil)
		#expect(editor.version == nil)
		#expect(!editor.save())
	}

	@Test func disappearanceRevokesCompletedAndQueuedVerification() async throws {
		let session = RadarrSession(installationID: UUID(), store: store, transport: Probe())
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.version != nil)
		editor.invalidate()
		#expect(editor.version == nil)
		#expect(!editor.save())
		editor.beginTest()
		let stale = try #require(editor.attempt)
		editor.invalidate()
		editor.beginTest()
		let current = try #require(editor.attempt)
		await editor.test(stale)
		#expect(editor.attempt == current)
		#expect(!editor.save())
		await editor.test(current)
		#expect(editor.save())
	}

	@Test func editsInvalidateVerificationAndNeverForwardSavedKey() async {
		let session = RadarrSession(installationID: UUID(), store: store, transport: Probe())
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		editor.secret = UUID().uuidString
		#expect(!editor.save())
		await editor.test()
		#expect(editor.save())
		#expect(editor.secret.isEmpty)
		editor.address = "http://other.invalid/movies"
		await editor.test()
		#expect(editor.problem == .key)
		#expect(!editor.save())
		#expect(session.address == address)
	}

	@Test func sameHostKeepsKeysSeparateAcrossForgetAndRelaunch() async throws {
		let left = UUID()
		let right = UUID()
		let leftKey = UUID().uuidString
		let rightKey = UUID().uuidString
		func open(_ id: UUID, _ key: String) -> RadarrSession {
			RadarrSession(installationID: id, store: store, transport: Probe(expectedKey: key))
		}
		for (id, key) in [(left, leftKey), (right, rightKey)] {
			let editor = ConnectionForm.Model(session: open(id, key))
			editor.address = address
			editor.secret = key
			await editor.test()
			#expect(editor.save())
		}
		let session = open(left, leftKey)
		let old = session.generation
		let editor = ConnectionForm.Model(session: session)
		await editor.test()
		#expect(editor.forget())
		#expect(!editor.save())
		#expect(session.generation != old)
		#expect(!open(left, leftKey).isConfigured)
		let other = open(right, rightKey)
		_ = try await other.withClient { try await $0.systemStatus() }
		let leftTabs = RadarrSession.preferenceKey("tabs", installationID: left)
		#expect(leftTabs != RadarrSession.preferenceKey("tabs", installationID: right))
		try RadarrSession.removeCredentials(installationID: right, store: store)
		#expect(!open(right, rightKey).isConfigured)
	}

	@Test(arguments: [true, false]) func invalidatesInFlightWork(forget: Bool) async throws {
		let session = RadarrSession(installationID: UUID(), store: store, transport: Probe())
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		await editor.test()
		let (events, started) = AsyncStream<Void>.makeStream()
		let request = Task {
			try await session.withClient { _ in
				started.yield(())
				try await Task.sleep(for: .seconds(5))
			}
		}
		for await _ in events { break }
		#expect(forget ? editor.forget() : editor.save())
		await #expect(throws: CancellationError.self) { try await request.value }
	}

	@Test func rejectedCredentialLeavesNoPrivateDetails() async throws {
		let session = RadarrSession(installationID: UUID(), store: store, transport: Probe(status: 401))
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = UUID().uuidString
		await editor.test()
		let problem = try #require(editor.problem)
		#expect(problem == .key)
		let safe = !problem.subtitle.contains(editor.secret) && !problem.subtitle.contains(address)
		#expect(safe)
		#expect(!editor.save())
	}

	@Test(arguments: ["6.0.4.10291", "6.4.4.10685", "6.1.2.3", "7.1.2.11103"])
	func testBeforeSaveAndRestore(_ version: String) async throws {
		let id = UUID()
		let key = UUID().uuidString
		let probe = Probe(version: version, expectedKey: key)
		let session = RadarrSession(installationID: id, store: store, transport: probe)
		let editor = ConnectionForm.Model(session: session)
		editor.address = address
		editor.secret = key
		#expect(!editor.save())
		await editor.test()
		#expect(editor.problem == nil)
		#expect(editor.version == version)
		#expect(!session.isConfigured)
		try #require(editor.save())
		let restored = RadarrSession(installationID: id, store: store, transport: probe)
		#expect(restored.isConfigured)
		#expect(restored.address == address)
		#expect(restored.generation == session.generation)
		let status = try await restored.withClient { try await $0.systemStatus() }
		#expect(status.appName == "Radarr")
		#expect(status.version == version)
	}
}
