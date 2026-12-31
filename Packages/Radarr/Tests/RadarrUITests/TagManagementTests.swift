import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor TagServer: RadarrTransport {
	private var indexers = "[]"
	private var label = "harbor"
	private var rules = "[]"
	private var persistThen404 = false
	private var createdTag: String?
	func loseCreateReply() { persistThen404 = true }

	func seedTitleRule(_ term: String) {
		rules = #"""
			[{"id":12,"name":"Original","tags":[7],"removeTagsAutomatically":false,"specifications":[
			{"implementation":"TitleSpecification","name":"Title","required":false,"negate":false,
			"fields":[{"name":"value","type":"tag","value":["\#(term)"]}]}]}]
			"""#
	}

	private func updatedRule(_ request: URLRequest) throws -> String {
		let data = try #require(request.httpBody)
		var rule = try JSONDecoder().decode(TagRule.self, from: data)
		let term = try #require(rule.specifications.first?.fields.first?.terms.first)
		#expect(term.utf8.elementsEqual("^caf\u{E9}$".utf8))
		rule.specifications[0].fields[0].terms = ["^cafe\u{301}$"]
		let encoded = try JSONEncoder().encode([rule])
		rules = try #require(String(data: encoded, encoding: .utf8))
		return try #require(String(data: data, encoding: .utf8))
	}
	private(set) var writes: [String] = []
	let version: String
	init(_ version: String = "7.1.2.11103") { self.version = version }
	func occupy() { indexers = "[23]" }
	private var onReadback: (@MainActor @Sendable () -> Void)?
	func duringReadback(_ action: @escaping @MainActor @Sendable () -> Void) { onReadback = action }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe(version: version).send(request) }
		let body: String
		var status = 200
		let route = (request.httpMethod ?? "") + " " + url.path
		if request.httpMethod != "GET" { writes.append(route) }
		switch route {
		case "GET /movies/api/v3/tag":
			let extra = createdTag.map { "," + $0 } ?? ""
			body = #"[{"id":7,"label":"\#(label)"}\#(extra)]"#
			if !writes.isEmpty, let action = onReadback {
				onReadback = nil
				await action()
			}
		case "GET /movies/api/v3/tag/detail":
			body = #"""
				[{"id":7,"label":"\#(label)","indexerIds":\#(indexers),"notificationIds":[],"movieIds":[],
				"autoTagIds":[],"importListIds":[],"delayProfileIds":[],"releaseProfileIds":[],"downloadClientIds":[]}]
				"""#
		case "GET /movies/api/v3/autotagging": body = rules
		case "GET /movies/api/v3/autotagging/schema":
			body = #"[{"implementation":"MonitoredSpecification","implementationName":"Monitored","fields":[]}]"#
		case "POST /movies/api/v3/autotagging":
			let data = try #require(request.httpBody)
			var rule = try JSONDecoder().decode(TagRule.self, from: data)
			#expect(rule.id == 0 && rule.tags == [7] && rule.removeTagsAutomatically)
			#expect(rule.specifications.first?.name == "Monitored")
			rule.id = 19
			let encoded = try JSONEncoder().encode(rule)
			let saved = try #require(String(data: encoded, encoding: .utf8))
			rules = "[\(saved)]"
			body = persistThen404 ? "" : saved
			status = persistThen404 ? 404 : 201
		case "PUT /movies/api/v3/autotagging/12":
			body = try updatedRule(request)
			status = 202
		case "POST /movies/api/v3/tag" where persistThen404:
			let data = try #require(request.httpBody)
			let payload = try JSONDecoder().decode([String: String].self, from: data)
			#expect(payload == ["label": "night"])
			createdTag = #"{"id":11,"label":"night"}"#
			body = ""
			status = 404
		case "POST /movies/api/v3/tag": throw URLError(.timedOut)
		case "DELETE /movies/api/v3/tag/7":
			occupy()
			status = 409
			body = ""
		case "PUT /movies/api/v3/tag/7":
			let data = try #require(request.httpBody)
			let update = try JSONDecoder().decode(MovieAddChoices.Tag.self, from: data)
			if update.label == "reserved" {
				status = 422
				body = "[]"
				break
			}
			#expect(update.id == 7 && update.label == "night")
			label = update.label
			throw URLError(.timedOut)
		default: Issue.record("Unexpected tag operation"); throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct TagManagementTests {
	private func load(_ transport: TagServer) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		await session.tagManager.refresh()
		return session
	}

	@Test(arguments: [false, true])
	func persistedCreateAfter404ReconcilesOnce(isRule: Bool) async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let before = try #require(model.snapshot)
		var rule = TagRule()
		rule.name = "Weekend"
		rule.tags = [7]
		rule.removeTagsAutomatically = true
		rule.specifications = [try #require(before.schema.first).template]
		let change: TagChange = isRule ? .rule(rule) : .tag(nil, "night")
		await server.loseCreateReply()
		#expect(await model.submit(change, from: before))
		#expect(model.problem == nil)
		#expect(!model.uncertain)
		let after = try #require(model.snapshot)
		if isRule {
			#expect(after.rules.filter { $0.name == "Weekend" }.map(\.id) == [19])
			#expect(!before.rules.contains { $0.id == 19 })
		} else {
			#expect(after.tags.filter { $0.label == "night" }.map(\.id) == [11])
			#expect(!before.tags.contains { $0.id == 11 })
		}
		#expect(await !model.submit(change, from: before))
		let endpoint = isRule ? "autotagging" : "tag"
		#expect(await server.writes == ["POST /movies/api/v3/\(endpoint)"])
	}

	@Test(arguments: [false, true])
	func ruleRegexBytesMustMatch(atPreflight: Bool) async throws {
		let server = TagServer()
		await server.seedTitleRule("^caf\u{E9}$")
		let session = try await load(server)
		let model = session.tagManager
		let before = try #require(model.snapshot)
		var rule = try #require(before.rules.first)
		rule.name = "Updated"
		try #require(model.canSubmit(.rule(rule), from: before))
		if atPreflight { await server.seedTitleRule("^cafe\u{301}$") }
		#expect(await !model.submit(.rule(rule), from: before))
		if atPreflight {
			#expect(model.problem == .changed)
			#expect(await server.writes.isEmpty)
		} else {
			#expect(model.problem == .uncertain)
			#expect(model.uncertain)
			#expect(await !model.submit(.rule(rule), from: before))
			#expect(await server.writes == ["PUT /movies/api/v3/autotagging/12"])
		}
	}

	@Test func collisionAndNewIndexerBlockWrites() async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let snapshot = try #require(model.snapshot)
		#expect(!model.canSubmit(.tag(nil, "HarBor"), from: snapshot))
		await server.occupy()
		#expect(await !model.submit(.removeTag(7), from: snapshot))
		#expect(model.snapshot?.details.first?.indexerIds == [23])
		#expect(await server.writes.isEmpty)
	}

	@Test func schemaRuleDoesNotRunAnApplyCommand() async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let snapshot = try #require(model.snapshot)
		var rule = TagRule()
		rule.name = "Weekend"
		rule.tags = [7]
		rule.removeTagsAutomatically = true
		let condition = try #require(snapshot.schema.first)
		rule.specifications = [condition.template]
		#expect(await model.submit(.rule(rule), from: snapshot))
		let updated = try #require(model.snapshot)
		#expect(updated.rules.first?.id == 19)
		#expect(!model.canSubmit(.removeTag(7), from: updated))
		#expect(await server.writes == ["POST /movies/api/v3/autotagging"])
	}

	@Test func unconfirmedCreateRemainsBlockedAcrossRefresh() async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let original = try #require(model.snapshot)
		#expect(await !model.submit(.tag(nil, "night"), from: original))
		await model.refresh()
		let latest = try #require(model.snapshot)
		#expect(model.uncertain)
		#expect(await !model.submit(.tag(nil, "night"), from: latest))
		#expect(await server.writes == ["POST /movies/api/v3/tag"])
	}

	@Test func conflictRefreshesReferences() async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let snapshot = try #require(model.snapshot)
		#expect(await !model.submit(.removeTag(7), from: snapshot))
		#expect(model.problem == .inUse)
		#expect(model.snapshot?.details.first?.indexerIds == [23])
		#expect(await server.writes == ["DELETE /movies/api/v3/tag/7"])
	}

	@Test func uncertainRenameReconcilesOnlyItsInstallation() async throws {
		let server = TagServer("6.4.4.10685")
		let first = try await load(server)
		let second = try await load(TagServer())
		let snapshot = try #require(first.tagManager.snapshot)
		#expect(!second.tagManager.canSubmit(.tag(7, "night"), from: snapshot))
		#expect(await first.tagManager.submit(.tag(7, "Night"), from: snapshot))
		#expect(first.tagManager.snapshot?.tags.first?.label == "night")
		#expect(second.tagManager.snapshot?.tags.first?.label == "harbor")
		#expect(await server.writes == ["PUT /movies/api/v3/tag/7"])
	}

	@Test func validationRejectionAllowsCorrectionInSameDraft() async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let snapshot = try #require(model.snapshot)
		var draft = TagManager.Draft(snapshot: snapshot, tagID: 7, label: "reserved")
		#expect(await !model.submit(draft.change, from: draft.snapshot))
		#expect(model.problem == .rejected)
		#expect(await server.writes == ["PUT /movies/api/v3/tag/7"])
		model.problem = nil
		draft.label = "night"
		#expect(model.canSubmit(draft.change, from: draft.snapshot))
		#expect(await model.submit(draft.change, from: draft.snapshot))
		#expect(model.snapshot?.tags.first?.label == "night")
		#expect(await server.writes == ["PUT /movies/api/v3/tag/7", "PUT /movies/api/v3/tag/7"])
	}

	@Test func tagEventInvalidatesMatchingRenameReadback() async throws {
		let server = TagServer()
		let session = try await load(server)
		let model = session.tagManager
		let snapshot = try #require(model.snapshot)
		await server.duringReadback { session.recordActivity(.tag) }
		#expect(await !model.submit(.tag(7, "night"), from: snapshot))
		#expect(model.problem == .uncertain)
		#expect(model.stale)
		#expect(model.snapshot?.tags.first?.label == "harbor")
		model.acknowledge()
		#expect(model.uncertain)
		await model.refresh()
		#expect(model.snapshot?.tags.first?.label == "night")
		#expect(model.uncertain)
		#expect(await server.writes == ["PUT /movies/api/v3/tag/7"])
	}

	@Test func eventWhileResolvingCredentialsStopsWrite() async throws {
		let server = TagServer()
		let session = try await load(server)
		let snapshot = try #require(session.tagManager.snapshot)
		session.mutationCredentialWait = { [weak session] in await session?.recordActivity(.tag) }
		#expect(await !session.tagManager.submit(.removeTag(7), from: snapshot))
		#expect(await server.writes.isEmpty)
	}
}
