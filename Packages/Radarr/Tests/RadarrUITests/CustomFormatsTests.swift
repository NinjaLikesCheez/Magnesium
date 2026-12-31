import Foundation
import RadarrAPI
import SwiftUI
import Testing

@testable import RadarrUI

private actor FormatServer: RadarrTransport {
	let version: String
	init(_ version: String) { self.version = version }
	private(set) var writes: [String] = []
	var score = 0
	func markInUse() { score = 50 }
	let condition = #"""
		{"name":"Title","implementation":"Title","required":false,"negate":false,
		"fields":[{"name":"value","value":"wide"}]}
		"""#
	var threshold: String?
	func changeThreshold(_ key: String) { threshold = key }
	enum Mode {
		case normal, deleteAll, reject, missingProfile, missingItem, wrongScore, changedValue
		case persisted404, incomplete404, missing404
	}
	var mode = Mode.normal
	func simulate(_ mode: Mode) { self.mode = mode }

	private var profiles: String {
		var limits = ["minFormatScore": 0, "cutoffFormatScore": 0, "minUpgradeFormatScore": 1]
		if let threshold { limits[threshold] = 5 }
		let keys = limits.map { "\"\($0.key)\":\($0.value)" }.sorted().joined(separator: ",")
		let ids = saved != nil && mode == .missingProfile ? [9] : [9, 10]
		let rows = ids.map { id in
			var items = removed && mode == .deleteAll ? [] : [#"{"format":2,"score":\#(score)}"#]
			if saved != nil && !(id == 10 && (mode == .missingItem || mode == .incomplete404)) {
				items.append(#"{"format":3,"score":\#(id == 10 && mode == .wrongScore ? 1 : 0)}"#)
			}
			return #"{"id":\#(id),"name":"Cinema",\#(keys),"formatItems":[\#(items.joined(separator: ","))]}"#
		}
		return "[" + rows.joined(separator: ",") + "]"
	}
	var removed = false
	var saved: [CustomFormat]?
	private var driftOnReadback = false
	func seedTitleFormat(_ pattern: String) throws {
		let row = #"""
			{"id":3,"name":"Original","includeCustomFormatWhenRenaming":false,"specifications":[
			{"name":"Title","implementation":"Title","required":false,"negate":false,
			"fields":[{"name":"value","value":"\#(pattern)"}]}]}
			"""#
		saved = [try JSONDecoder().decode(CustomFormat.self, from: Data(row.utf8))]
		driftOnReadback = true
	}

	private func saveTitleFormat(_ data: Data, url: URL) throws -> (Data, URLResponse) {
		var row = try JSONDecoder().decode(CustomFormat.self, from: data)
		guard case .text(let pattern) = row.specifications.first?.fields.first?.value else {
			throw URLError(.cannotParseResponse)
		}
		#expect(pattern.utf8.elementsEqual("^caf\u{E9}$".utf8))
		let reply = try response(row, url: url, status: 202)
		row.specifications[0].fields[0].value = .text("^cafe\u{301}$")
		saved = [row]
		return reply
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe(version: version).send(request) }
		let route = (request.httpMethod ?? "") + " " + url.path
		if request.httpMethod != "GET" { writes.append(route) }
		let body: String
		switch route {
		case "GET /movies/api/v3/customformat/schema": body = "[\(condition)]"
		case "GET /movies/api/v3/customformat":
			if removed && mode == .deleteAll { body = "[]"; break }
			if let saved { return try response(saved, url: url, status: 200) }
			let rows = (removed ? [2] : [1, 2]).map { id in
				#"{"id":\#(id),"name":"Wide \#(id)","includeCustomFormatWhenRenaming":false,"specifications":[\#(condition)]}"#
			}
			body = "[" + rows.joined(separator: ",") + "]"
		case "GET /movies/api/v3/qualityprofile":
			body = profiles
		case "POST /movies/api/v3/customformat", "PUT /movies/api/v3/customformat/3":
			if mode == .reject { return try response([String](), url: url, status: 400) }
			if mode == .missing404 { return try response([String](), url: url, status: 404) }
			let data = try #require(request.httpBody)
			if driftOnReadback { return try saveTitleFormat(data, url: url) }
			var object = try JSONDecoder().decode([String: FilterValue].self, from: data)
			let create = request.httpMethod == "POST"
			#expect(object["id"] == (create ? nil : .integer(3)))
			object["id"] = .integer(3)
			if case .list(let list) = object["specifications"], case .object(var spec) = list.first {
				spec["implementationName"] = .text("Release Title")
				spec["infoLink"] = .text("https://example.invalid/title")
				spec["fields"] = .list([.object([
					"name": .text("value"), "type": .text("textbox"), "label": .text("Expression"),
					"value": .text(mode == .changedValue ? "different" : "wide"),
				])])
				object["specifications"] = .list([.object(spec)])
			}
			let row = try JSONDecoder().decode(CustomFormat.self, from: JSONEncoder().encode(object))
			saved = [row]
			if mode == .persisted404 || mode == .incomplete404 { return try response([String](), url: url, status: 404) }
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
			if mode == .deleteAll { body = "{}"; break }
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
		let compact = #"""
			{"name":"Wide 1","includeCustomFormatWhenRenaming":false,"specifications":[
			{"name":"Title","implementation":"Title","required":false,"negate":false,"fields":{"value":"wide"}}]}
			"""#
		var draft = try CustomFormat.importing(compact)
		#expect(draft.specifications.first?.fields.first?.value == .text("wide"))
		#expect(model.review(.save(draft)) == nil)
		draft.name = "New"
		model.draft = draft
		let create = try #require(model.review(.save(draft)))
		await model.submit(create)
		#expect(model.draft == nil)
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

	@Test(arguments: ["minFormatScore", "cutoffFormatScore", "minUpgradeFormatScore"])
	func thresholdOnlyDriftAndReset(_ key: String) async throws {
		let server = FormatServer("7.1.2.11103")
		let session = try await load(server)
		let model = session.customFormats
		let review = try #require(model.review(.delete([1, 2])))
		await server.changeThreshold(key)
		await model.submit(review)
		#expect(model.problem == .changed)
		await model.refresh()
		#expect(model.review(.delete([2])) == nil)
		#expect(model.review(.delete([1])) != nil)
		#expect(await server.writes.isEmpty)
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func successfulBulkDelete(_ version: String) async throws {
		let server = FormatServer(version)
		let session = try await load(server)
		await server.simulate(.deleteAll)
		let model = session.customFormats
		let review = try #require(model.review(.delete([1, 2])))
		await model.submit(review)
		#expect(model.problem == nil)
		#expect(model.snapshot?.rows.isEmpty == true)
		#expect(await server.writes == ["DELETE /movies/api/v3/customformat/bulk"])
	}

	@Test(arguments: [false, true])
	func formatRegexBytesMustMatch(atPreflight: Bool) async throws {
		let server = FormatServer("7.1.2.11103")
		try await server.seedTitleFormat("^caf\u{E9}$")
		let session = try await load(server)
		let model = session.customFormats
		var draft = try #require(model.snapshot?.rows.first)
		draft.name = "Updated"
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		if atPreflight { try await server.seedTitleFormat("^cafe\u{301}$") }
		await model.submit(review)
		#expect(model.draft == draft)
		if atPreflight {
			#expect(model.problem == .changed)
			#expect(await server.writes.isEmpty)
		} else {
			#expect(model.problem == .uncertain)
			#expect(model.unconfirmed == [3])
			await model.submit(review)
			#expect(await server.writes == ["PUT /movies/api/v3/customformat/3"])
		}
	}

	@Test func persistedCreationDespite404IsVerifiedWithoutReplay() async throws {
		let server = FormatServer("7.1.2.11103")
		let session = try await load(server)
		let model = session.customFormats
		var draft = try CustomFormat.importing(#require(model.snapshot?.rows.first).exported())
		draft.name = "New"
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		await server.simulate(.persisted404)
		await model.submit(review)
		#expect(model.problem == nil)
		#expect(model.draft == nil)
		#expect(model.snapshot?.rows.first?.id == 3)
		#expect(model.snapshot?.profiles.flatMap { $0.formatItems.filter { $0.format == 3 }.map(\.score) } == [0, 0])
		await model.submit(review)
		#expect(await server.writes == ["POST /movies/api/v3/customformat"])
	}

	@Test(arguments: [
		FormatServer.Mode.missingItem, .missingProfile, .wrongScore, .changedValue, .incomplete404, .missing404,
	])
	private func incompleteCreation(_ mode: FormatServer.Mode) async throws {
		let server = FormatServer("7.1.2.11103")
		let session = try await load(server)
		let model = session.customFormats
		var draft = try CustomFormat.importing(#require(model.snapshot?.rows.first).exported())
		draft.name = "New"
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		await server.simulate(mode)
		await model.submit(review)
		#expect(model.problem == .uncertain)
		#expect(model.draft == draft)
		#expect(model.unconfirmed == [0])
		#expect(model.review(.save(draft)) == nil)
		await model.refresh()
		await model.submit(review)
		#expect(model.problem == .uncertain)
		#expect(model.draft == draft)
		#expect(await server.writes.count == 1)
		if mode != .changedValue && mode != .missing404 {
			await server.simulate(.normal)
			await model.refresh()
			#expect(model.problem == nil)
			#expect(model.draft == nil)
			#expect(await server.writes == ["POST /movies/api/v3/customformat"])
		}
	}

	@Test(arguments: [false, true])
	func discardedEditorCannotEditReopenedDraft(newFormat: Bool) async throws {
		let session = try await load(FormatServer("7.1.2.11103"))
		let model = session.customFormats
		let view = CustomFormats(session: session, name: "Cinema")
		let saved = try #require(model.snapshot?.rows.first)
		let row = newFormat ? CustomFormat() : saved
		model.draft = row
		let old = view.draftBinding(for: row)
		let name = old.name
		let toggle = old.includeWhenRenaming
		model.draft = nil
		model.draft = row
		let current = view.draftBinding(for: row)
		current.name.wrappedValue = "Current"
		current.includeWhenRenaming.wrappedValue = true
		name.wrappedValue = "Late update"
		toggle.wrappedValue = false
		#expect(model.draft?.name == "Current")
		#expect(model.draft?.includeWhenRenaming == true)
	}

	@Test func removedBindingCannotEditItsSuccessor() async throws {
		let session = try await load(FormatServer("7.1.2.11103"))
		let model = session.customFormats
		let catalog = try #require(model.snapshot)
		let template = try #require(catalog.schema.first)
		var draft = CustomFormat()
		draft.specifications = [template.formatTemplate, template.formatTemplate]
		model.draft = draft
		let view = CustomFormats(session: session, name: "Cinema")
		let editor = FormatConditions(draft: view.draftBinding(for: draft), catalog: catalog)
		let stale = editor.binding(for: draft.specifications[0])
		model.draft?.specifications.removeFirst()
		stale.wrappedValue.name = "Late update"
		#expect(model.draft?.specifications.first?.name == draft.specifications[1].name)
	}

	@Test func rejectedDraftSurvivesPreflightAndValidation() async throws {
		let server = FormatServer("7.1.2.11103")
		let session = try await load(server)
		let model = session.customFormats
		var draft = try CustomFormat.importing(#require(model.snapshot?.rows.first).exported())
		draft.name = "New"
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		await server.changeThreshold("minFormatScore")
		await model.submit(review)
		#expect(model.draft == draft)
		#expect(model.problem == .changed)
		await model.refresh()
		await model.submit(review)
		#expect(await server.writes.isEmpty)
		#expect(model.draft == draft)
		await server.simulate(.reject)
		let next = try #require(model.review(.save(draft)))
		await model.submit(next)
		#expect(model.problem == .rejected)
		#expect(model.draft == draft)
		#expect(model.unconfirmed.isEmpty)
		let retry = try #require(model.review(.save(draft)))
		model.draft = nil
		await model.submit(retry)
		#expect(model.problem == nil)
		#expect(await server.writes.count == 1)
	}

	@Test func correctedDraftCanBeSubmittedAfterValidationRejection() async throws {
		let server = FormatServer("7.1.2.11103")
		let session = try await load(server)
		let model = session.customFormats
		var draft = try CustomFormat.importing(#require(model.snapshot?.rows.first).exported())
		draft.name = "New"
		model.draft = draft
		let review = try #require(model.review(.save(draft)))
		await server.simulate(.reject)
		await model.submit(review)
		#expect(model.problem == .rejected)
		#expect(model.draft == draft)
		model.draft?.name = "Corrected"
		#expect(model.problem == nil)
		await server.simulate(.normal)
		await model.submit(review)
		#expect(await server.writes.count == 1)
		let corrected = try #require(model.draft)
		let retry = try #require(model.review(.save(corrected)))
		await model.submit(retry)
		#expect(model.problem == nil)
		#expect(model.draft == nil)
		#expect(model.snapshot?.rows.first?.name == "Corrected")
		#expect(await server.writes == Array(repeating: "POST /movies/api/v3/customformat", count: 2))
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
