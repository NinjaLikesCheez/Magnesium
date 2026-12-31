import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor FormatServer: RadarrTransport {
	let version: String
	init(_ version: String) { self.version = version }
	private(set) var writes: [String] = []
	var score = 0
	func markInUse() { score = 50 }
	let condition = #"{"name":"Title","implementation":"Title","required":false,"negate":false,"fields":[]}"#
	var removed = false
	var saved: [CustomFormat]?
	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe(version: version).send(request) }
		let route = (request.httpMethod ?? "") + " " + url.path
		if request.httpMethod != "GET" { writes.append(route) }
		let body: String
		switch route {
		case "GET /movies/api/v3/customformat/schema": body = "[\(condition)]"
		case "GET /movies/api/v3/customformat":
			if let saved { return try response(saved, url: url, status: 200) }
			let rows = (removed ? [2] : [1, 2]).map { id in
				#"{"id":\#(id),"name":"Wide \#(id)","includeCustomFormatWhenRenaming":false,"specifications":[\#(condition)]}"#
			}
			body = "[" + rows.joined(separator: ",") + "]"
		case "GET /movies/api/v3/qualityprofile":
			body = #"[{"id":9,"name":"Cinema","formatItems":[{"format":2,"score":\#(score)}]}]"#
		case "POST /movies/api/v3/customformat", "PUT /movies/api/v3/customformat/3":
			let data = try #require(request.httpBody)
			var object = try JSONDecoder().decode([String: FilterValue].self, from: data)
			let create = request.httpMethod == "POST"
			#expect(object["id"] == (create ? nil : .integer(3)))
			object["id"] = .integer(3)
			let row = try JSONDecoder().decode(CustomFormat.self, from: JSONEncoder().encode(object))
			saved = [row]
			return try response(row, url: url, status: create ? 201 : 202)
		case "PUT /movies/api/v3/customformat/bulk":
			let data = try #require(request.httpBody)
			let object = try JSONDecoder().decode([String: FilterValue].self, from: data)
			#expect(object == ["ids": .list([.integer(3)]), "includeCustomFormatWhenRenaming": .flag(true)])
			var rows = try #require(saved)
			rows[0].includeWhenRenaming = true
			saved = rows
			return try response(rows, url: url, status: version.hasPrefix("6.") ? 202 : 200)
		case "DELETE /movies/api/v3/customformat/bulk":
			let payload = try JSONDecoder().decode([String: [Int]].self, from: #require(request.httpBody))
			#expect(payload == ["ids": [1, 2]])
			removed = true
			throw URLError(.timedOut)
		default: Issue.record("Unexpected format route"); throw URLError(.unsupportedURL)
		}
		let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), reply)
	}

	private func response(_ value: some Encodable, url: URL, status: Int) throws -> (Data, URLResponse) {
		let reply = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (try JSONEncoder().encode(value), reply)
	}
}

@Suite @MainActor struct CustomFormatsTests {
	private func load(_ server: FormatServer) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		await session.customFormats.refresh()
		return session
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func partialDeletionNeverReplays(_ version: String) async throws {
		let server = FormatServer(version)
		let session = try await load(server)
		let model = session.customFormats
		let review = try #require(model.review(.delete([1, 2])))
		await model.submit(review)
		await model.refresh()
		await model.submit(review)
		#expect(model.problem == .uncertain)
		#expect(model.unconfirmed == [2])
		#expect(await server.writes == ["DELETE /movies/api/v3/customformat/bulk"])
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func importEditAndBulkChange(_ version: String) async throws {
		let server = FormatServer(version)
		let session = try await load(server)
		let model = session.customFormats
		let first = try #require(model.snapshot?.rows.first)
		var draft = try CustomFormat.importing(first.exported())
		#expect(model.review(.save(draft)) == nil)
		draft.name = "New"
		let create = try #require(model.review(.save(draft)))
		await model.submit(create)
		draft = try #require(model.snapshot?.rows.first)
		#expect(draft.id == 3)
		draft.specifications[0].negate = true
		let edit = try #require(model.review(.save(draft)))
		await model.submit(edit)
		let bulk = try #require(model.review(.rename([3], true)))
		await model.submit(bulk)
		#expect(model.problem == nil)
		#expect(model.snapshot?.rows.first?.includeWhenRenaming == true)
		#expect(await server.writes.count == 3)
	}

	@Test func invalidationDuringCredentialsBlocksWriteAndOtherSessionCannotReuseReview() async throws {
		let server = FormatServer("6.4.4.10685")
		let session = try await load(server)
		let other = try await load(server)
		let review = try #require(session.customFormats.review(.delete([2])))
		await other.customFormats.submit(review)
		session.mutationCredentialWait = { [weak session] in await session?.recordActivity(.formatPolicy) }
		await session.customFormats.submit(review)
		#expect(session.customFormats.problem == .changed)
		#expect(await server.writes.isEmpty)
	}

	@Test func collisionAndChangedImpactBlockDispatch() async throws {
		let server = FormatServer("7.1.2.11103")
		let session = try await load(server)
		let model = session.customFormats
		var draft = try #require(model.snapshot?.rows.first)
		draft.name = " wide 2 "
		#expect(model.review(.save(draft)) == nil)
		let review = try #require(model.review(.delete([2])))
		await server.markInUse()
		await model.submit(review)
		#expect(model.problem == .changed)
		await model.refresh()
		#expect(model.review(.delete([2])) == nil)
		#expect(await server.writes.isEmpty)
	}
}
