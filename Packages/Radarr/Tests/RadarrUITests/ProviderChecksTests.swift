import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite @MainActor struct ProviderChecksTests {
	private actor Gate {
		private var pending: CheckedContinuation<Void, Never>?
		private var released = false

		func pause() async {
			guard !released else { return }
			await withCheckedContinuation { pending = $0 }
		}

		func wait() async throws {
			let deadline = ContinuousClock.now + .seconds(3)
			while pending == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
			if pending == nil { release(); Issue.record("Provider request did not reach gate") }
		}

		func release() {
			released = true
			pending?.resume()
			pending = nil
		}
	}

	private actor Fixture: RadarrTransport {
		var gate: Gate?
		var fail = false
		func suspend(_ gate: Gate, fail: Bool = false) { self.gate = gate; self.fail = fail }
		var webhookField: String?
		func webhook(_ field: String) { webhookField = field }
		var writes = 0
		var required = false
		func requireUnknown() { required = true }
		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			if request.url?.lastPathComponent == "status" { return try await Probe().send(request) }
			if request.httpMethod == "POST" {
				writes += 1
				if let gate {
					await gate.pause()
					if Task.isCancelled { throw URLError(.cancelled) }
					let url = try #require(request.url)
					return (Data(), try #require(HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)))
				}
				throw URLError(.timedOut)
			}
			if webhookField != nil, let gate {
				await gate.pause()
				if fail { throw URLError(.timedOut) }
			}
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			if let webhookField {
				let webhook = #"""
					[{"id":3,"name":"Example","implementation":"Webhook","configContract":"WebhookSettings","fields":[
					{"name":"url","type":"url","value":"https://original.invalid"},
					\#(webhookField)]}]
					"""#
				return (Data(webhook.utf8), response)
			}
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

	@Test(arguments: [
		#"{"name":"headers","type":"keyValueList","privacy":"normal","value":[{"key":"Authorization","value":"synthetic"}]}"#,
		#"{"name":"extra","type":"textbox","value":{"nested":["synthetic"]}}"#,
		#"{"name":"customHeaders","type":"textbox","value":"synthetic"}"#,
		#"{"name":"signIn","type":"oAuth","value":"synthetic"}"#,
		#"{"name":"username","type":"textbox","value":"synthetic"}"#,
	])
	func savedWebhookCredentialsNeverFollowDestination(_ field: String) async throws {
		let fixture = Fixture()
		await fixture.webhook(field)
		let model = try await model(fixture)
		#expect(model.canTest)
		#expect(model.visible.last?.sensitive == true)
		model.set("url", .text("https://replacement.invalid"))
		#expect(!model.canTest)
		await model.run(.test)
		#expect(await fixture.writes == 0)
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

	@Test(arguments: [true, false])
	func invalidatedLoadCannotRestoreEditor(fail: Bool) async throws {
		let fixture = Fixture()
		let model = try await model(fixture)
		let previous = model.rows
		let gate = Gate()
		await fixture.webhook(#"{"name":"headers","type":"keyValueList","value":[]}"#)
		await fixture.suspend(gate, fail: fail)
		let load = Task { await model.load() }
		try await gate.wait()
		model.invalidate()
		await gate.release()
		await load.value
		#expect(model.rows == previous)
		#expect(!model.current && !model.busy && model.problem == nil)
		await model.run(.all)
		#expect(await fixture.writes == 0)
	}

	@Test(arguments: [true, false])
	func staleCredentialGateStopsDispatch(replace: Bool) async throws {
		let fixture = Fixture()
		let model = try await model(fixture)
		let gate = Gate()
		model.session.mutationCredentialWait = { await gate.pause() }
		let run = Task { await model.run(.test) }
		try await gate.wait()
		if replace {
			let form = ConnectionForm.Model(session: model.session)
			form.address = "https://replacement.invalid/movies"
			form.secret = UUID().uuidString
			await form.test()
			#expect(form.save())
		} else {
			model.invalidate()
		}
		await gate.release()
		await run.value
		#expect(!model.ready && model.result == nil && model.problem == nil)
		#expect(await fixture.writes == 0)
	}

	@Test(arguments: [true, false])
	func interruptedPostCannotReplay(cancel: Bool) async throws {
		let fixture = Fixture()
		let model = try await model(fixture)
		let gate = Gate()
		await fixture.suspend(gate)
		let run = Task { await model.run(.test) }
		try await gate.wait()
		if cancel { run.cancel() } else { model.invalidate() }
		await gate.release()
		await run.value
		#expect(model.problem == (cancel ? .uncertain : nil))
		#expect(model.result == nil && !model.ready)
		await model.run(.test)
		#expect(await fixture.writes == 1)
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
