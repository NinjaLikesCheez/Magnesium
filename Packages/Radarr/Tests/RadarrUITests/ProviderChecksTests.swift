import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite @MainActor struct ProviderChecksTests {
	private actor Fixture: RadarrTransport {
		var writes = 0
		var required = false
		func requireUnknown() { required = true }
		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			if request.url?.lastPathComponent == "status" { return try await Probe().send(request) }
			if request.httpMethod == "POST" { writes += 1; throw URLError(.timedOut) }
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let body = #"""
				[{"id":3,"name":"Sample","implementation":"Example","configContract":"Settings","fields":[
				{"name":"access_token","type":"textbox","value":"synthetic"},
				{"name":"hidden","type":"textbox","hidden":"hiddenIfNotSet","value":""},
				{"name":"advanced","type":"checkbox","advanced":true,"value":true},
				{"name":"signIn","type":"oAuth"},{"name":"future","type":"future","required":\#(required)}]}]
				"""#
			return (Data(body.utf8), response)
		}
	}

	private func model(_ fixture: Fixture) async throws -> ProviderChecks.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: fixture)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		#expect(form.save())
		let model = ProviderChecks.Model(session: session, kind: .notification)
		await model.load()
		model.select(3)
		return model
	}

	@Test func unsupportedRequiredAndCancelledAuthorization() async throws {
		let fixture = Fixture()
		await fixture.requireUnknown()
		let model = try await model(fixture)
		#expect(model.visible.map(\.name) == ["access_token", "signIn", "future"])
		#expect(model.visible.first?.sensitive == true)
		model.advanced = true
		#expect(model.visible.contains { $0.name == "advanced" })
		model.authorizing = true
		#expect(model.authorizationURL?.path == "/movies/settings/connect")
		model.authorizing = false
		#expect(model.authorizationURL == nil)
		#expect(!model.canTest)
		await model.run(.test)
		#expect(await fixture.writes == 0)
	}

	@Test func changedProviderOrInstallationCannotReuseSelection() async throws {
		let fixture = Fixture()
		let first = try await model(fixture)
		let other = Fixture()
		let second = try await model(other)
		await fixture.requireUnknown()
		await first.run(.all)
		#expect(first.problem == .stale)
		#expect(await fixture.writes == 0)
		#expect(second.canTest)
		await second.run(.all)
		#expect(await other.writes == 1)
		#expect(await fixture.writes == 0)
	}

	@Test func staleCredentialAndUncertainTestNeverReplay() async throws {
		let fixture = Fixture()
		let model = try await model(fixture)
		let session = model.session
		session.mutationCredentialWait = { await session.recordActivity(.connected) }
		await model.run(.test)
		#expect(await fixture.writes == 0)
		session.mutationCredentialWait = nil
		await model.load()
		model.select(3)
		await model.run(.test)
		#expect(model.problem == .uncertain)
		await model.run(.test)
		#expect(await fixture.writes == 1)
	}
}
