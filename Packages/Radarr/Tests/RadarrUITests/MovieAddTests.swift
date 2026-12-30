import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor AddTransport: RadarrTransport {
	enum Scenario: Sendable { case normal, root, profile, tag, existing, conflict, lost, delayed }
	private var scenario = Scenario.normal
	private(set) var writes = 0
	func set(_ next: Scenario) { scenario = next }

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
		#expect(await transport.writes == 1)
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
