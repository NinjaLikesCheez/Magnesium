import Common
import Foundation
import TautulliAPI
import Testing

@testable import TautulliUI

@Suite @MainActor
struct EndpointTests {
	private let store = InMemoryKeychain()

	private func setup() throws -> ConnectionForm.Model {
		let session = ServerDirectory(store: store).session(UUID())
		let active = try Connection(
			address: "https://remote.invalid/path", apiKey: String(repeating: "a", count: 32),
			headers: ["X-Remote": "example"])
		try session.save(.server(active), generation: session.generation)
		let model = ConnectionForm.Model(session: session)
		model.selectAlternate(true)
		return model
	}

	private func enterAlternate(_ model: ConnectionForm.Model) {
		model.address = "https://local.invalid/base"
		model.key = String(repeating: "b", count: 32)
		model.headers = [.init(name: "X-Local", value: "sample")]
	}

	@Test func savesSeparatelyAndSwitchesOnlyAfterFreshVerification() async throws {
		let model = try setup()
		let session = model.session
		let original = try #require(session.connection)
		#expect(!model.canReuse)
		enterAlternate(model)
		let local = try model.candidate()
		#expect(local.headers.keys.sorted() == ["X-Local"])
		#expect(!model.saveTested(switchToAlternate: true))
		model.beginTest()
		let token = try #require(model.attempt)
		var checked: [Connection] = []
		await model.verify(
			token,
			identity: {
				checked.append($0); return "machine"
			}, probe: { _ in })
		#expect(checked == [original, local])
		#expect(model.saveTested())
		#expect(session.connection == original)
		let restored = ServerDirectory(store: store).session(session.id)
		#expect(restored.alternate == local)
		let editor = ConnectionForm.Model(session: restored)
		editor.selectAlternate(true)
		#expect(try editor.candidate() == local)
		editor.beginTest()
		let retry = try #require(editor.attempt)
		await editor.verify(
			retry,
			identity: { endpoint in
				#expect(endpoint == local)
				return "machine"
			}, probe: { _ in })
		#expect(restored.connection == original)
		#expect(editor.saveTested(switchToAlternate: true))
		let reopened = ServerDirectory(store: store).session(session.id)
		#expect(reopened.connection == local)
		#expect(reopened.alternate == original)
		try ServerDirectory(store: store).remove(session.id)
		#expect(ServerDirectory(store: store).session(session.id).alternate == nil)
	}

	@Test func mismatchedIdentityOrStaleAttemptCannotSave() async throws {
		let model = try setup()
		enterAlternate(model)
		model.beginTest()
		let token = try #require(model.attempt)
		await model.verify(token, identity: { $0 == model.session.connection ? "one" : "two" }, probe: { _ in })
		#expect(model.mismatch != nil)
		#expect(!model.saveTested())
		model.beginTest()
		let retry = try #require(model.attempt)
		await model.verify(
			retry,
			identity: { _ in
				model.selectAlternate(false)
				return "one"
			}, probe: { _ in Issue.record("Superseded probe") })
		#expect(!model.saveTested())
		#expect(model.session.alternate == nil)
	}

	@Test func failedAlternateDoesNotFallBackOrSwitch() async throws {
		let model = try setup()
		enterAlternate(model)
		let original = model.session.connection
		let generation = model.session.generation
		model.beginTest()
		let token = try #require(model.attempt)
		var attempts = 0
		await model.verify(
			token, identity: { _ in "one" },
			probe: { endpoint in
				attempts += 1
				#expect(endpoint != original)
				throw TautulliError.tls
			})
		#expect(attempts == 1)
		#expect(model.problem == .api(.tls))
		#expect(!model.saveTested(switchToAlternate: true))
		#expect(model.session.generation == generation)
		#expect(model.session.connection == original)
	}

	@Test func downgradeBlockedBeforeAnyRequest() async throws {
		let model = try setup()
		for alternate in [true, false] {
			model.selectAlternate(alternate)
			model.address = "http://local.invalid"
			model.key = String(repeating: "c", count: 32)
			model.beginTest()
			let token = try #require(model.attempt)
			await model.verify(
				token,
				identity: { _ in
					Issue.record("Unexpected identity lookup"); return "one"
				},
				probe: { _ in Issue.record("Unexpected probe") })
			#expect(model.problem == .api(.invalidConnection))
			#expect(!model.saveTested())
		}
	}
}
