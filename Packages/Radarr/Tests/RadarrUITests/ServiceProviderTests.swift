import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite @MainActor struct ServiceProviderTests {
	private actor Sender: RadarrTransport {
		var writes: [String] = []
		var loseReply = false
		func interrupt() { loseReply = true }
		var providers = [3: "First", 5: "Second", 7: "Other"]
		func rename() { providers[3] = "Changed" }
		var saved = #"""
			{"id":3,"name":"Example","implementation":"Webhook","configContract":"WebhookSettings","tags":[],
			"supportsOnGrab":true,"onGrab":false,"supportsOnUpgrade":false,"onUpgrade":false,
			"fields":[{"name":"url","type":"textbox","value":"https://example.invalid/private"}]}
			"""#

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			if url.lastPathComponent == "status" { return try await Probe().send(request) }
			var status = 200
			var body = "[]"
			if request.httpMethod == "PUT" {
				writes.append(url.path)
				#expect(url.query == nil)
				let data = try #require(request.httpBody)
				saved = try #require(String(data: data, encoding: .utf8))
				let value = try JSONDecoder().decode(FilterValue.self, from: data)
				#expect(value["onGrab"] == .flag(true))
				#expect(value["onUpgrade"] == .flag(false))
				if loseReply { throw URLError(.timedOut) }
				status = 202
				body = saved
			} else if request.httpMethod == "DELETE" {
				writes.append(url.path)
				#expect(url.query == nil)
				let data = try #require(request.httpBody)
				let payload = try JSONDecoder().decode(FilterValue.self, from: data)
				#expect(payload == .object(["ids": .list([.integer(3), .integer(5)])]))
				providers[3] = nil
				if loseReply { throw URLError(.timedOut) }
				if url.path.contains("/downloadclient/") { providers[5] = nil }
				body = ""
			} else if request.httpMethod != "GET" {
				writes.append(url.path)
				status = 400
			} else if url.lastPathComponent == "notification" {
				body = "[\(saved)]"
			} else if url.path.hasSuffix("/config/indexer") {
				body = #"{"id":1,"rssSyncInterval":30}"#
			} else if ["indexer", "downloadclient"].contains(url.lastPathComponent) {
				let rows = providers.keys.sorted().map { id in
					#"""
					{"id":\#(id),"name":"\#(providers[id] ?? "")","implementation":"Demo",
					"configContract":"DemoSettings","fields":[]}
					"""#
				}
				body = "[\(rows.joined(separator: ","))]"
			}
			return (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: status,
				httpVersion: nil, headerFields: nil)))
		}
	}

	private func editor(_ sender: Sender, kind: ProviderKind = .notification) async throws -> ProviderManagement.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: sender)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		#expect(form.save())
		let model = ProviderManagement.Model(session: session, kind: kind)
		await model.load()
		model.checks.select(3)
		return model
	}

	@Test(arguments: [true, false]) func reviewedSaveNeverTestsOrReplays(lostReply: Bool) async throws {
		let sender = Sender()
		let model = try await editor(sender)
		#expect(await sender.writes.isEmpty)
		#expect(model.checks.visible.first?.sensitive == true)
		model.checks.change("onUpgrade", .flag(true))
		model.checks.change("onGrab", .flag(true))
		#expect(model.checks.draft?["onUpgrade"] == .flag(false))
		if lostReply { await sender.interrupt() }
		model.prepare(.save)
		#expect(model.review != nil)
		await model.confirm()
		await model.confirm()
		#expect(await sender.writes == ["/movies/api/v3/notification/3"])
		#expect(model.checks.rows.first?["onGrab"] == .flag(true))
		#expect((model.problem == .uncertain) == lostReply)
	}

	@Test(arguments: [true, false]) func testApprovalRequiresExactBytes(nested: Bool) async throws {
		let sender = Sender()
		let model = try await editor(sender)
		let field = try #require(model.checks.visible.first)
		let approved = "https://example.invalid/\u{e9}"
		let changed = "https://example.invalid/e\u{301}"
		#expect(approved == changed)
		#expect(!approved.utf8.elementsEqual(changed.utf8))
		func update(_ value: String) {
			if nested {
				model.checks.edit(field, secret: .replace(value))
			} else {
				model.checks.change("name", .text(value))
			}
		}
		update(approved)
		model.prepare(.test)
		try #require(model.review != nil)
		update(changed)
		#expect(model.allowed(.test))
		await model.confirm()
		#expect(model.problem == .stale)
		#expect(await sender.writes.isEmpty)
	}

	@Test(arguments: [ProviderManagement.Action.save, .test, .bulkRemove, .sync, .remove, .bulk, .globals])
	func adminOwnershipRequiredAtDispatch(action: ProviderManagement.Action) async throws {
		let sender = Sender()
		let model = try await editor(sender, kind: action == .save || action == .test ? .notification : .indexer)
		if action == .bulkRemove || action == .bulk {
			model.switchMode(.bulk)
			model.bulk.ids = [3, 5]
			if action == .bulk { model.bulk.changes["priority"] = .integer(2) }
		}
		if action == .save { model.checks.change("onGrab", .flag(true)) }
		if action == .globals {
			model.switchMode(.globals)
			model.config?.values["rssSyncInterval"] = .integer(45)
		}
		let session = model.session
		let owner = UUID()
		session.adminWrite = owner
		#expect(!model.allowed(action))
		await model.checks.run(.all)
		#expect(await sender.writes.isEmpty)
		session.adminWrite = nil
		model.prepare(action)
		try #require(model.review != nil)
		session.mutationCredentialWait = { [weak session] in
			await MainActor.run { [weak session] in
				#expect(session?.adminWrite != nil)
				session?.adminWrite = owner
			}
		}
		await model.confirm()
		#expect(session.adminWrite == owner)
		#expect(await sender.writes.isEmpty)
	}

	@Test func failedExplicitTestDoesNotSaveOrDiscardDraft() async throws {
		let sender = Sender()
		let model = try await editor(sender)
		model.checks.change("onGrab", .flag(true))
		model.prepare(.test)
		model.cancel()
		await model.confirm()
		#expect(await sender.writes.isEmpty)
		model.prepare(.test)
		await model.confirm()
		#expect(model.checks.problem == .invalid)
		#expect(model.session.adminWrite == nil)
		#expect(model.problem == nil)
		#expect(model.checks.draft?["onGrab"] == .flag(true))
		#expect(await sender.writes == ["/movies/api/v3/notification/test"])
	}

	@Test(arguments: [ProviderKind.indexer, .downloadclient], [true, false])
	func bulkRemovalReadsBackWithoutReplay(kind: ProviderKind, lostReply: Bool) async throws {
		let sender = Sender()
		let model = try await editor(sender, kind: kind)
		model.switchMode(.bulk)
		#expect(!model.allowed(.bulkRemove))
		model.bulk.ids = [5, 3]
		model.prepare(.bulkRemove)
		#expect(model.review?.targets.map(\.name) == ["First", "Second"])
		#expect(await sender.writes.isEmpty)
		if lostReply { await sender.interrupt() }
		await model.confirm()
		await model.confirm()
		#expect(await sender.writes == ["/movies/api/v3/\(kind.rawValue)/bulk"])
		let partial = lostReply || kind == .indexer
		#expect(model.unmatched.map(\.name) == (partial ? ["Second"] : []))
		#expect(model.problem == (partial ? .uncertain : nil))
		#expect(model.bulk.ids.isEmpty)
	}

	@Test func bulkRemovalRejectsStaleNames() async throws {
		let sender = Sender()
		let model = try await editor(sender, kind: .indexer)
		model.switchMode(.bulk)
		model.bulk.ids = [3, 5]
		model.prepare(.bulkRemove)
		await sender.rename()
		await model.confirm()
		#expect(model.problem == .stale)
		#expect(await sender.writes.isEmpty)
	}

	@Test func staleReviewCannotDispatch() async throws {
		let sender = Sender()
		let model = try await editor(sender)
		model.prepare(.remove)
		model.checks.session.recordActivity(.connected)
		await model.confirm()
		#expect(await sender.writes.isEmpty)
	}
}
