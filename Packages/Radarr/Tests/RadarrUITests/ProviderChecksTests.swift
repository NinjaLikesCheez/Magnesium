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
		var requests = 0
		var writes = 0
		var paired = false
		var posted: Data?
		func pairProviders() { paired = true }
		var required = false
		func requireUnknown() { required = true }
		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			requests += 1
			if request.url?.lastPathComponent == "status" { return try await Probe().send(request) }
			if request.httpMethod == "POST" {
				writes += 1
				if paired { posted = request.httpBody }
				if let gate {
					await gate.pause()
					let url = try #require(request.url)
					if url.lastPathComponent == "newznabCategories" {
						if fail { throw URLError(.timedOut) }
						let data = Data(#"{"options":[{"value":2000,"name":"Movies"}]}"#.utf8)
						return (data, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
					}
					if Task.isCancelled { throw URLError(.cancelled) }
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
			if paired {
				let fields = #"[{"name":"apiKey","type":"password","value":"********"}]"#
				let body = #"""
					[{"id":3,"name":"A","implementation":"Webhook","configContract":"WebhookSettings","fields":\#(fields)},
					{"id":4,"name":"B","implementation":"Webhook","configContract":"WebhookSettings","fields":\#(fields)}]
					"""#
				return (Data(body.utf8), response)
			}
			if url.lastPathComponent == "indexer" {
				let body = #"""
					[{"id":3,"name":"Sample","implementation":"Newznab","configContract":"NewznabSettings","fields":[
					{"name":"apiKey","type":"textbox","value":"********"},
					{"name":"categories","type":"select","selectOptionsProviderAction":"newznabCategories","value":[]}]}]
					"""#
				return (Data(body.utf8), response)
			}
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

	private func model(_ fixture: Fixture, kind: ProviderKind = .notification) async throws -> ProviderChecks.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: fixture)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		#expect(form.save())
		let model = ProviderChecks.Model(session: session, kind: kind)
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
		#"{"name":"tags","type":"tag","value":[{"value":"synthetic"}]}"#,
		#"{"name":"tags","type":"tag","value":[["synthetic"]]}"#,
		#"{"name":"headers","type":"tag","value":["synthetic"]}"#,
		#"{"name":"mode","type":"select","value":["synthetic"],"selectOptions":[{"value":1}]}"#,
		#"{"name":"mode","type":"select","value":"synthetic","selectOptions":[{"value":1}]}"#,
	])
	func savedWebhookCredentialsNeverFollowDestination(_ field: String) async throws {
		let fixture = Fixture()
		await fixture.webhook(field)
		let model = try await model(fixture)
		#expect(model.canTest)
		#expect(model.visible.last?.sensitive == true)
		let url = try #require(model.visible.first { $0.name == "url" })
		model.set(url, .text("https://replacement.invalid"))
		#expect(!model.canTest)
		await model.run(.test)
		#expect(await fixture.writes == 0)
	}

	@Test(arguments: [false, true])
	func byteDistinctDestinationStopsBeforePreflight(nested: Bool) async throws {
		let fixture = Fixture()
		let saved = "https://original.invalid/caf\u{E9}"
		let edited = "https://original.invalid/cafe\u{301}"
		let initial = nested ? #"{"paths":["\#(saved)"]}"# : #""\#(saved)""#
		await fixture.webhook(#"""
			{"name":"apiKey","type":"password","value":"********"},
			{"name":"endpoint","type":"url","value":\#(initial)}
			"""#)
		let model = try await model(fixture)
		let field = try #require(model.visible.first { $0.name == "endpoint" })
		let requests = await fixture.requests
		#expect(model.canTest)
		if nested {
			model.set(field, .object(["paths": .list([.text(edited)])]))
		} else {
			model.edit(field, secret: .replace(edited))
		}
		let draft = try #require(model.draft)
		let data = try JSONEncoder().encode(draft)
		let payload = try JSONDecoder().decode(ProviderResource.self, from: data)
		let value = try #require(payload.fields.last?["value"])
		let sent = nested ? value["paths"].items.first?.string : value.string
		#expect(sent?.utf8.elementsEqual(edited.utf8) == true)
		#expect(!model.canTest)
		await model.run(.test)
		#expect(await fixture.requests == requests)
		model.set(field, field.value)
		#expect(model.canTest)
	}

	@Test func byteDistinctDestinationDuringPreflightStopsWrite() async throws {
		let fixture = Fixture()
		func fields(_ path: String) -> String {
			#"""
			{"name":"apiKey","type":"password","value":"********"},
			{"name":"endpoint","type":"url","value":"https://original.invalid/\#(path)"}
			"""#
		}
		await fixture.webhook(fields("caf\u{E9}"))
		let model = try await model(fixture)
		#expect(model.canTest)
		await fixture.webhook(fields("cafe\u{301}"))
		await model.run(.test)
		#expect(model.problem == .stale)
		#expect(await fixture.writes == 0)
	}

	@Test(arguments: ["select", "tagSelect", "device"], ["[]", "[7]"])
	func typedMultiChoiceEdits(kind: String, initial: String) async throws {
		let fixture = Fixture()
		await fixture.webhook(#"""
			{"name":"targets","type":"\#(kind)","required":true,"value":\#(initial),
			"selectOptions":[{"name":"Numeric","value":7},{"name":"Text","value":"7"},{"name":"Off","value":false}]}
			"""#)
		let model = try await model(fixture)
		let field = try #require(model.visible.last)
		#expect(field.supported && !field.sensitive)
		#expect(model.canTest == (initial != "[]"))
		if initial == "[]" { model.choose(field, at: 0) }
		model.choose(field, at: 1)
		#expect(model.draft?.fields.last?["value"] == .list([.integer(7), .text("7")]))
		#expect(model.canTest)
		model.choose(field, at: 0)
		#expect(model.draft?.fields.last?["value"] == .list([.text("7")]))
		model.choose(field, at: 1)
		#expect(model.draft?.fields.last?["value"] == .list([]))
		#expect(!model.canTest)
		model.choose(field, at: 0)
		#expect(model.draft?.fields.last?["value"] == .list([.integer(7)]))
		model.choose(field, at: 2)
		let data = try JSONEncoder().encode(model.draft)
		let decoded = try JSONDecoder().decode(ProviderResource.self, from: data)
		#expect(decoded.fields.last?["value"] == .list([.integer(7), .flag(false)]))
		#expect(model.canTest)
	}

	@Test(arguments: ["[]", #"["one"]"#])
	func tagEdits(initial: String) async throws {
		let fixture = Fixture()
		await fixture.webhook(#"{"name":"labels","type":"tag","value":\#(initial)}"#)
		let model = try await model(fixture)
		let field = try #require(model.visible.last)
		#expect(field.supported && !field.sensitive)
		model.setTags(field, text: "one,2")
		#expect(model.draft?.fields.last?["value"] == .list([.text("one"), .text("2")]))
		model.setTags(field, text: "")
		#expect(model.draft?.fields.last?["value"] == .list([]))
		model.setTags(field, text: "two")
		#expect(model.draft?.fields.last?["value"] == .list([.text("two")]))
	}

	@Test func stringSelectStaysScalar() async throws {
		let fixture = Fixture()
		await fixture.webhook(#"""
			{"name":"mode","type":"select","value":"7",
			"selectOptions":[{"name":"Numeric","value":7},{"name":"Text","value":"7"}]}
			"""#)
		let model = try await model(fixture)
		let field = try #require(model.visible.last)
		#expect(field.supported && !field.sensitive)
		model.choose(field, at: 0)
		#expect(model.draft?.fields.last?["value"] == .integer(7))
		model.choose(field, at: 1)
		#expect(model.draft?.fields.last?["value"] == .text("7"))
		#expect(model.edits.isEmpty)
	}

	@Test func delayedSecretSetterCannotCrossProviders() async throws {
		let fixture = Fixture()
		await fixture.pairProviders()
		let model = try await model(fixture)
		let field = try #require(model.visible.first)
		try #require(model.original?.id == 3 && field.sensitive && field.supported)
		// Capture the same field as ProviderSecretInput's setter, not the current selection at delivery.
		let deliver = { (value: String) in model.edit(field, secret: .replace(value)) }
		deliver("first-edit")
		try #require(model.edits[field.name] == .replace("first-edit"))

		model.select(4)
		let selected = try #require(model.original)
		try #require(selected.id == 4 && selected.fields == [field.row] && model.edits.isEmpty)
		deliver("late-from-A")
		#expect(model.edits.isEmpty)
		#expect(model.draft == selected)
		let gate = Gate()
		await gate.release()
		await fixture.suspend(gate)
		await model.run(.test)
		#expect(await fixture.writes == 1)
		let body = try #require(await fixture.posted)
		let sent = try JSONDecoder().decode(ProviderResource.self, from: body)
		#expect(sent.id == 4)
		#expect(sent.fields == selected.fields)
		#expect(body.range(of: Data("late-from-A".utf8)) == nil)

		let fresh = try #require(model.visible.first)
		model.edit(fresh, secret: .replace("fresh-B"))
		#expect(model.edits[field.name] == .replace("fresh-B"))
		#expect(model.draft?.fields.first?["value"] == .text("fresh-B"))
		#expect(model.secret(for: field) == .unchanged)
		model.select(4)
		model.edit(fresh, secret: .replace("late-from-B"))
		#expect(model.edits.isEmpty && model.draft == selected)
	}

	@Test func delayedInputsCannotEditReselectedProvider() async throws {
		let fixture = Fixture()
		await fixture.webhook(#"""
			{"name":"tags","type":"tag","value":[]},
			{"name":"mode","type":"select","value":1,"selectOptions":[{"name":"Other","value":2}]}
			"""#)
		let model = try await model(fixture)
		let url = try #require(model.visible.first { $0.name == "url" })
		let tags = try #require(model.visible.first { $0.name == "tags" })
		let mode = try #require(model.visible.first { $0.name == "mode" })
		model.select(3)
		model.set(url, .text("https://late.invalid"))
		model.setTags(tags, text: "late")
		model.choose(mode, at: 0)
		#expect(model.draft == model.original)

		model.set(try #require(model.visible.first { $0.name == "url" }), .text("https://fresh.invalid"))
		model.setTags(try #require(model.visible.first { $0.name == "tags" }), text: "fresh")
		model.choose(try #require(model.visible.first { $0.name == "mode" }), at: 0)
		let values = model.draft?.fields.map { $0["value"] }
		#expect(values == [.text("https://fresh.invalid"), .list([.text("fresh")]), .integer(2)])
	}

	@Test func repeatedSecretEditsRestoreOriginalBeforeReplacingAgain() async throws {
		let fixture = Fixture()
		await fixture.webhook(#"{"name":"password","type":"password","hidden":"hiddenIfNotSet","value":"********"}"#)
		let model = try await model(fixture)
		let field = try #require(model.visible.last)
		let url = try #require(model.visible.first { $0.name == "url" })
		model.set(url, .text("https://replacement.invalid"))
		#expect(!model.canTest)
		for replacement in ["first", "second"] {
			model.edit(field, secret: .replace(replacement))
			#expect(model.draft?.fields.last?["value"] == .text(replacement))
			#expect(model.canTest)
		}
		model.edit(field, secret: .clear)
		#expect(model.draft?.fields.last?["value"] == .text(""))
		#expect(model.edits[field.name] == .clear)
		#expect(model.visible.last?.name == field.name)
		model.edit(field, secret: .unchanged)
		#expect(model.draft?.fields.last == field.row)
		#expect(model.edits.isEmpty && !model.canTest)
		model.edit(field, secret: .replace("final"))
		#expect(model.draft?.fields.last?["value"] == .text("final"))
		#expect(model.original?.fields.last == field.row)
		#expect(model.canTest)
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

	private func replaceConnection(_ model: ProviderChecks.Model) async {
		let form = ConnectionForm.Model(session: model.session)
		form.address = "https://replacement.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		#expect(form.save())
		#expect(model.generation != model.session.generation)
	}

	@Test func loadedCategoriesAllowTypedEditsWithStoredKey() async throws {
		let fixture = Fixture()
		let model = try await model(fixture, kind: .indexer)
		let gate = Gate()
		await gate.release()
		await fixture.suspend(gate)
		await model.run(.categories)
		let field = try #require(model.visible.last)
		#expect(model.options.count == 1)
		model.set(field, .integer(2000))
		#expect(!model.canTest)
		model.set(field, .list([.text("2000")]))
		#expect(!model.canTest)
		model.set(field, .list([]))
		model.choose(field, at: 0)
		#expect(model.draft?.fields.last?["value"] == .list([.integer(2000)]))
		#expect(model.canTest)
		model.choose(field, at: 0)
		#expect(model.draft == model.original)
		model.choose(field, at: 0)
		#expect(model.draft?.fields.last?["value"] == .list([.integer(2000)]))
		#expect(model.canTest)
	}

	@Test(arguments: [true, false], [true, false])
	func lateCategoriesCannotRestoreOptions(replace: Bool, fail: Bool) async throws {
		let fixture = Fixture()
		let model = try await model(fixture, kind: .indexer)
		let gate = Gate()
		await fixture.suspend(gate, fail: fail)
		let run = Task { await model.run(.categories) }
		try await gate.wait()
		#expect(await fixture.writes == 1)
		if replace { await replaceConnection(model) } else { model.invalidate() }
		await gate.release()
		await run.value
		#expect(model.options.isEmpty && model.result == nil && model.problem == nil)
		#expect(!model.busy && !model.ready)
		await model.run(.categories)
		#expect(await fixture.writes == 1)
	}

	@Test func replacementAfterDispatchCannotPublishOrReplayTest() async throws {
		let fixture = Fixture()
		let model = try await model(fixture)
		let gate = Gate()
		await fixture.suspend(gate)
		let run = Task { await model.run(.test) }
		try await gate.wait()
		#expect(await fixture.writes == 1)
		await replaceConnection(model)
		await gate.release()
		await run.value
		#expect(!model.ready && !model.busy && model.result == nil && model.problem == nil)
		await model.run(.test)
		#expect(await fixture.writes == 1)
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
			await replaceConnection(model)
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
