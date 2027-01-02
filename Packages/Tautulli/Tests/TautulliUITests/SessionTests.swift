import Common
import Foundation
import MagnesiumModule
import TautulliAPI
import Testing

@testable import TautulliUI

@Suite @MainActor
struct SessionTests {
	private func example() throws -> Connection {
		try Connection(
			address: "https://example.invalid/media", apiKey: String(repeating: "a", count: 32),
			headers: ["X-Example": "synthetic"])
	}

	@Test func isolatedInstallationsSurviveRelaunchAndSelectiveRemoval() throws {
		#expect(ModuleDefinition.tautulli.allowsMultiple)
		let store = InMemoryKeychain()
		let directory = ServerDirectory(store: store)
		let first = directory.session(UUID())
		let second = directory.session(UUID())
		#expect(directory.session(first.id) === first)
		let value = try example()
		try first.save(.server(value), generation: first.generation)
		try second.save(.demo, generation: second.generation)
		let relaunched = ServerDirectory(store: store)
		let live = relaunched.session(first.id)
		let demo = relaunched.session(second.id)
		#expect(live.connection == value)
		#expect(live.client != nil)
		#expect(demo.isConfigured && demo.isDemo)
		#expect(demo.client == nil)
		let old = live.generation
		let unchanged = demo.generation
		try relaunched.remove(first.id)
		#expect(live.generation != old)
		#expect(!live.isConfigured)
		#expect(throws: Problem.storage) { try live.save(.demo, generation: live.generation) }
		#expect(demo.generation == unchanged)
		let next = ServerDirectory(store: store)
		#expect(!next.session(first.id).isConfigured)
		#expect(next.session(second.id).isDemo)
		try ServerDirectory(store: store).remove(second.id)
		#expect(!ServerDirectory(store: store).session(second.id).isConfigured)
	}

	@Test func addressChangeDoesNotForwardSecrets() throws {
		let session = ServerDirectory(store: InMemoryKeychain()).session(UUID())
		let value = try example()
		try session.save(.server(value), generation: session.generation)
		let model = ConnectionForm.Model(session: session)
		#expect(try model.candidate() == value)
		model.address += "/other"
		#expect(throws: TautulliError.invalidConnection) { _ = try model.candidate() }
		model.key = String(repeating: "b", count: 32)
		let edited = try model.candidate()
		#expect(edited.headers.isEmpty)
		#expect(edited.apiKey != value.apiKey)
	}

	@Test func offlinePlexStillVerifiesTautulliButEditsInvalidateTest() async throws {
		let session = ServerDirectory(store: InMemoryKeychain()).session(UUID())
		let model = ConnectionForm.Model(session: session)
		let value = try example()
		model.address = value.address
		model.key = value.apiKey
		model.beginTest()
		let token = try #require(model.attempt)
		await model.test(token) { _ in throw TautulliError.plexOffline }
		#expect(model.plexOffline)
		#expect(model.tested != nil)
		#expect(!session.isConfigured)
		model.key = String(repeating: "c", count: 32)
		#expect(model.tested == nil)
		model.beginTest()
		let retry = try #require(model.attempt)
		await model.test(retry) { _ in throw TautulliError.rejected }
		#expect(model.problem == .api(.rejected))
		#expect(model.tested == nil)
	}

	@Test func removalDuringProbeDiscardsLateResult() async throws {
		let directory = ServerDirectory(store: InMemoryKeychain())
		let session = directory.session(UUID())
		try session.save(.server(example()), generation: session.generation)
		let model = ConnectionForm.Model(session: session)
		model.beginTest()
		let token = try #require(model.attempt)
		await model.test(token) { _ in try directory.remove(session.id) }
		#expect(!session.isConfigured)
		#expect(model.tested == nil)
		#expect(model.problem == nil)
	}
}
