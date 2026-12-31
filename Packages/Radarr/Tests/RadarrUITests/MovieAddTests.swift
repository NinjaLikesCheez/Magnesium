import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor AddTransport: RadarrTransport {
	enum Scenario: Sendable { case normal, root, profile, tag, existing, conflict, lost, delayed }
	private var scenario = Scenario.normal
	private(set) var writes = 0
	func set(_ next: Scenario) { scenario = next }
	private var holdPositive = false
	private(set) var waiting = false
	func hold(_ value: Bool) { holdPositive = value }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let saved = #"{"id":91,"tmdbId":42}"#
		let body: String
		var status = 200
		switch url.lastPathComponent {
		case "status": return try await Probe().send(request)
		case "rootfolder": body = #"[{"id":1,"path":"/Movies","accessible":\#(scenario != .root)}]"#
		case "qualityprofile": body = scenario == .profile ? "[]" : #"[{"id":2,"name":"HD"}]"#
		case "tag": body = scenario == .tag ? "[]" : #"[{"id":3,"label":"blue"}]"#
		case "movie" where request.httpMethod == "POST":
			writes += 1
			if scenario == .lost || scenario == .delayed { throw URLError(.timedOut) }
			status = scenario == .conflict ? 400 : 201
			body = status == 201 ? saved : "private"
		case "movie":
			#expect(url.query == "tmdbId=42")
			let visible = scenario == .existing || (writes > 0 && (scenario == .conflict || scenario == .lost))
			body = visible ? "[\(saved)]" : "[]"
			if visible, holdPositive, !waiting {
				waiting = true
				defer { waiting = false }
				let deadline = ContinuousClock.now + .seconds(60)
				while holdPositive, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
				#expect(!holdPositive)
			}
		default:
			Issue.record("Unexpected endpoint")
			throw RadarrError.invalidURL
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieAddTests {
	private let transport = AddTransport()

	private func form() async throws -> MovieAdd.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let movie = try JSONDecoder().decode(LookupMovie.self, from: Data(#"{"tmdbId":42,"title":"Harbor"}"#.utf8))
		let model = MovieAdd.Model(session: session, movie: movie)
		await model.load()
		#expect(!model.canAdd)
		let roots = session.rootFolders
		await roots.refresh()
		model.root = roots.choice(for: try #require(roots.items?.first))
		model.profile = try #require(model.choices?.profiles.first)
		model.tags = [try #require(model.choices?.tags.first)]
		model.search = true
		#expect(model.canAdd)
		return model
	}

	@Test(arguments: [AddTransport.Scenario.root, .profile, .tag])
	fileprivate func staleSelectionBlocksWrite(_ scenario: AddTransport.Scenario) async throws {
		let model = try await form()
		await transport.set(scenario)
		await model.submit()
		#expect(model.problem == .stale)
		#expect(!model.canAdd)
		#expect(await transport.writes == 0)
	}

	@Test(arguments: [AddTransport.Scenario.normal, .existing, .conflict, .lost])
	fileprivate func opensVerifiedLibraryID(_ scenario: AddTransport.Scenario) async throws {
		let model = try await form()
		await transport.set(scenario)
		await model.submit()
		await model.submit()
		#expect(model.savedID == 91)
		#expect(model.problem == nil)
		#expect(await transport.writes == (scenario == .existing ? 0 : 1))
	}

	@Test func emptyReadAfterTimeoutOnlyAllowsRecheckingEvenAfterReopening() async throws {
		let model = try await form()
		await transport.set(.delayed)
		await model.submit()
		#expect(model.uncertain)
		await model.submit()
		let reopened = MovieAdd.Model(session: model.session, movie: model.movie)
		await reopened.load()
		#expect(reopened.uncertain)
		await transport.set(.existing)
		await reopened.checkLibrary()
		#expect(reopened.savedID == 91)
		#expect(!model.canAdd)
		await model.checkLibrary()
		#expect(model.savedID == 91)
		#expect(model.problem == nil)
		#expect(await transport.writes == 1)
	}

	@Test(arguments: [false, true])
	func lateLibraryMatchCannotReleaseReplacementAdd(explicitCheck: Bool) async throws {
		let original = try await form()
		let replacement = try #require(original.forSelection(original.movie))
		if explicitCheck {
			await transport.set(.delayed)
			await original.submit()
		}
		await transport.set(.lost)
		await transport.hold(true)
		let read = Task {
			if explicitCheck { await original.checkLibrary() } else { await original.submit() }
		}
		let deadline = ContinuousClock.now + .seconds(60)
		while !(await transport.waiting), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
		guard await transport.waiting else {
			await transport.hold(false)
			await read.value
			Issue.record("Expected a suspended library match")
			return
		}
		let checker = Discover.Model(session: original.session)
		await checker.checkPending()
		#expect(checker.results[42] == .owned)
		await transport.set(.delayed) // Removed after confirmation; the next POST also loses its reply.
		await replacement.submit()
		#expect(replacement.uncertain)
		await transport.hold(false)
		await read.value
		#expect(original.savedID == nil)
		#expect(original.session.additions[42] == .uncertain)
		await replacement.submit()
		#expect(await transport.writes == 2)
	}

	@Test func noCollectionOrReplacedConnectionCannotSubmit() async throws {
		let model = try await form()
		model.monitor = .movieAndCollection
		#expect(!model.canAdd)
		await model.submit()
		model.monitor = .none
		model.session.invalidateForRemoval(removed: true)
		await model.submit()
		#expect(await transport.writes == 0)
	}
}
