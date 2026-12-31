import Foundation
import RadarrAPI
import SwiftUI
import Testing

@testable import RadarrUI

private actor PolicyServer: RadarrTransport {
	let version: String
	init(_ version: String) { self.version = version }
	private(set) var writes: [String] = []
	private var order = [2, 3, 4, 1]
	func changeOrder() { order.swapAt(1, 2) }
	private var accept = false
	private var hasFormat = true
	func removeFormat() { hasFormat = false }
	private var hasIndexer = true
	func removeIndexer() { hasIndexer = false }
	private var profile: String {
		let formats = hasFormat ? #"[{"format":3,"name":"Style","score":-10}]"# : "[]"
		return #"""
			{"id":7,"name":"Example","upgradeAllowed":true,"cutoff":2,"language":{"id":-2,"name":"Original"},
			"minFormatScore":-20,"cutoffFormatScore":0,"minUpgradeFormatScore":1,"formatItems":\#(formats),
			"items":[{"quality":{"id":2,"name":"Two"},"allowed":true,"items":[]}]}
			"""#
	}
	private var release = #"""
		{"id":9,"name":"Scope","enabled":true,"tags":[],"required":["one"],"ignored":[],"indexerId":8,"extra":true}
		"""#
	func allowMove() { accept = true }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe(version: version).send(request) }
		let route = (request.httpMethod ?? "") + " " + url.path
		let text: String
		switch route {
		case "GET /movies/api/v3/tag": text = #"[{"id":2,"label":"A"},{"id":3,"label":"B"},{"id":4,"label":"C"}]"#
		case "GET /movies/api/v3/delayprofile": text = rows()
		case "GET /movies/api/v3/movie", "GET /movies/api/v3/collection": text = "[]"
		case "GET /movies/api/v3/importlist": text = #"[{"qualityProfileId":7}]"#
		case "GET /movies/api/v3/qualityprofile": text = "[\(profile)]"
		case "GET /movies/api/v3/qualityprofile/schema":
			text = profile.replacingOccurrences(of: #""id":7"#, with: #""id":0"#)
		case "GET /movies/api/v3/language": text = #"[{"id":-2,"name":"Original"}]"#
		case "GET /movies/api/v3/releaseprofile": text = "[\(release)]"
		case "GET /movies/api/v3/indexer": text = hasIndexer ? #"[{"id":8,"name":"Source"}]"# : "[]"
		case "PUT /movies/api/v3/releaseprofile/9":
			writes.append(route)
			let data = try #require(request.httpBody)
			let fields = try JSONDecoder().decode([String: FilterValue].self, from: data)
			#expect(fields["extra"] == .flag(true))
			#expect(fields["required"] == .list([.text("/a{1,2}/i")]))
			#expect(fields["formatItems"] == nil)
			if accept {
				release = try #require(String(data: data, encoding: .utf8))
				throw URLError(.timedOut)
			}
			let reply = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
			return (Data("[]".utf8), reply)
		case "PUT /movies/api/v3/delayprofile/reorder/4":
			writes.append(route)
			#expect(url.query == "after=2")
			guard accept else { throw URLError(.timedOut) }
			changeOrder()
			text = rows()
		default: Issue.record("Unexpected policy route"); throw URLError(.unsupportedURL)
		}
		let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(text.utf8), reply)
	}

	private func rows() -> String {
		let resources = order.enumerated().reversed().map { index, id in
			let tags = id == 1 ? "[]" : "[\(id)]"
			return #"""
				{"id":\#(id),"order":\#(index + 1),"tags":\#(tags),"enableTorrent":true,"enableUsenet":true,
				"preferredProtocol":"torrent","torrentDelay":0,"usenetDelay":0,"bypassIfHighestQuality":false,
				"bypassIfAboveCustomFormatScore":false,"minimumCustomFormatScore":0}
				"""#
		}
		return "[" + resources.joined(separator: ",") + "]"
	}
}

@Suite @MainActor struct ReleasePoliciesTests {
	private func connect(_ server: PolicyServer) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		return session
	}

	private func load(_ server: PolicyServer) async throws -> ReleasePolicies.Model {
		let model = ReleasePolicies.Model(session: try await connect(server))
		await model.load(.delay)
		return model
	}

	@Test func discardedFieldsCannotChangeReopenedProfile() async throws {
		let model = try await load(PolicyServer("7.1.2.11103"))
		let row = try #require(model.catalog?.rows.first)
		model.draft = row
		let old = try #require(model.fields)
		let delay = old.integer("torrentDelay")
		delay.wrappedValue = 1
		old.flag("enableUsenet").wrappedValue = false
		delay.wrappedValue = 12
		#expect(model.draft?[int: "torrentDelay"] == 12)
		#expect(model.draft?[flag: "enableUsenet"] == false)
		await model.discard()
		model.draft = row
		delay.wrappedValue = 99
		old.flag("enableTorrent").wrappedValue = false
		#expect(model.draft == row)
	}

	@Test func removedTermCannotOverwriteSuccessorEvenAfterAppend() async throws {
		let model = try await load(PolicyServer("7.1.2.11103"))
		await model.load(.terms)
		var row = try #require(model.catalog?.rows.first)
		row[terms: "required"] = ["first", "second"]
		model.draft = row
		let fields = try #require(model.fields)
		let first = fields.term("required", at: 0)
		first.wrappedValue = "f"
		first.wrappedValue = "fresh"
		#expect(first.wrappedValue == "fresh")
		fields.removeTerm("required", at: 0)
		model.fields?.appendTerm("required")
		first.wrappedValue = "late"
		fields.removeTerm("required", at: 0)
		#expect(model.draft?[terms: "required"] == ["second", ""])
	}

	@Test func writeRequiresOwnershipThroughDispatch() async throws {
		let server = PolicyServer("7.1.2.11103")
		let session = try await connect(server)
		let model = ReleasePolicies.Model(session: session)
		await model.load(.delay)
		let request = try #require(model.review(.raise(4)))
		let other = UUID()
		session.adminWrite = other
		await model.submit(request)
		#expect(session.adminWrite == other)
		#expect(await server.writes.isEmpty)
		session.adminWrite = nil
		session.mutationCredentialWait = { [weak session] in
			await MainActor.run { [weak session] in
				#expect(session?.adminWrite != nil)
				session?.adminWrite = other
			}
		}
		await model.submit(request)
		#expect(model.problem == .changed)
		#expect(session.adminWrite == other)
		#expect(await server.writes.isEmpty)
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func moveReadsServerOrder(_ version: String) async throws {
		let server = PolicyServer(version)
		let model = try await load(server)
		#expect(model.review(.delete(1)) == nil)
		#expect(model.review(.raise(1)) == nil)
		let review = try #require(model.review(.raise(4)))
		await server.allowMove()
		await model.submit(review)
		#expect(model.problem == nil)
		#expect(model.catalog?.rows.map(\.id) == [2, 4, 3, 1])
		#expect(await server.writes.count == 1)
	}

	@Test func inUseProfileAndRemovedFormatPreventWrites() async throws {
		let server = PolicyServer("7.1.2.11103")
		let model = try await load(server)
		await model.load(.quality)
		let deletion = try #require(model.review(.delete(7)))
		await model.submit(deletion)
		#expect(model.problem == .inUse)
		var draft = try #require(model.catalog?.rows.first)
		draft.formats[0][int: "score"] = -12
		model.draft = draft
		let save = try #require(model.review(.save(draft)))
		await server.removeFormat()
		await model.submit(save)
		#expect(model.problem == .changed)
		#expect(model.draft == draft)
		#expect(await server.writes.isEmpty)
	}

	@Test func scopedTermsRetainDraftAndReconcileTimeout() async throws {
		let server = PolicyServer("6.4.4.10685")
		let model = try await load(server)
		await model.load(.terms)
		var draft = try #require(model.catalog?.rows.first)
		draft[terms: "required"] = ["/a{1,2}/i"]
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		await model.submit(review)
		#expect(model.problem == .rejected)
		#expect(model.draft == draft)
		await model.submit(review)
		#expect(await server.writes.count == 1)
		await server.allowMove()
		draft[flag: "enabled"] = false
		model.draft = draft
		let revised = try #require(model.review(.save(draft)))
		await model.submit(revised)
		#expect(model.problem == nil)
		#expect(model.catalog?.rows == [draft])
		#expect(await server.writes.count == 2)
	}

	@Test func removedIndexerNeverBroadensScope() async throws {
		let server = PolicyServer("7.1.2.11103")
		let model = try await load(server)
		await model.load(.terms)
		var draft = try #require(model.catalog?.rows.first)
		draft[terms: "ignored"] = ["two"]
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		await server.removeIndexer()
		await model.submit(review)
		#expect(model.problem == .changed)
		#expect(model.draft?[int: "indexerId"] == 8)
		#expect(await server.writes.isEmpty)
	}

	@Test func driftBeforeDispatchBlocksMove() async throws {
		let server = PolicyServer("7.1.2.11103")
		let model = try await load(server)
		let review = try #require(model.review(.raise(4)))
		await server.changeOrder()
		await model.submit(review)
		#expect(model.problem == .changed)
		#expect(await server.writes.isEmpty)
	}

	@Test func failedMoveNeverReplays() async throws {
		let server = PolicyServer("7.1.2.11103")
		let model = try await load(server)
		let review = try #require(model.review(.raise(4)))
		await model.submit(review)
		await model.load(.delay)
		await model.submit(review)
		#expect(model.problem == .uncertain)
		#expect(model.catalog?.rows.map(\.id) == [2, 3, 4, 1])
		#expect(await server.writes.count == 1)
	}
}
