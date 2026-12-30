import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor FilterTransport: RadarrTransport {
	static let item = """
		{"id":7,"type":"movieIndex","label":"Harbor nights","filters":[
		{"key":"title","type":"contains","value":["harbor"]},
		{"key":"monitored","type":"equal","value":[false]}]}
		"""
	private var replies: [String?]
	private(set) var methods: [String] = []

	init(_ replies: [String?]) { self.replies = replies }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		#expect(url.path.hasPrefix("/movies/api/v3/customfilter"))
		methods.append(try #require(request.httpMethod))
		try #require(!replies.isEmpty)
		guard let reply = replies.removeFirst() else { throw URLError(.timedOut) }
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(reply.utf8), response)
	}
}

@Suite @MainActor struct SavedMovieFiltersTests {
	private let list = "[\(FilterTransport.item)]"

	private func load(_ transport: FilterTransport) async throws -> SavedMovieFilters.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		let model = SavedMovieFilters.Model(session: session)
		await model.refresh()
		return model
	}

	@Test func previewMatchesApplicationWithoutChangingLocalPreferences() async throws {
		let model = try await load(FilterTransport([list]))
		let filter = try #require(model.items?.first)
		let json = """
			[{"id":1,"title":"Harbor","monitored":false},{"id":2,"title":"Harbor"},
			{"id":3,"title":"Harbor","monitored":true},{"id":4,"title":"Hill","monitored":false}]
			"""
		let movies = try JSONDecoder().decode([MovieSummary].self, from: Data(json.utf8))
		let draft = FilterDraft(filter)
		let preview = try await MovieChoices().visible(movies, search: "", rules: draft.rules)
		#expect(preview.map(\.id) == [1])
		model.apply(filter)
		let local = MovieChoices(filter: .monitored)
		let applied = try await local.visible(movies, search: "bor", rules: model.active?.filters)
		#expect(applied.map(\.id) == [1])
		#expect(local.filter == .monitored)
	}

	@Test func staleSnapshotRetainsSelectionUntilConfirmedRemoval() async throws {
		let model = try await load(FilterTransport([list, nil, "[]"]))
		let selected = try #require(model.items?.first)
		model.apply(selected)
		await model.refresh()
		#expect(model.active == selected)
		#expect(model.stale)
		await model.refresh()
		#expect(model.active == nil)
		#expect(!model.stale)
		#expect(model.unavailable)
	}

	@Test func draftPreservesTypesAndRejectsIncompleteClauses() async throws {
		var draft = FilterDraft(nil)
		draft.rows.append(.init(field: .year))
		#expect(draft.rules == nil)
		draft.rows[1].comparison = .greaterThanOrEqual
		draft.rows[1].input = "2000"
		let rules = try #require(draft.rules)
		let json = """
			[{"id":1,"year":2000,"monitored":true},{"id":2,"year":1999,"monitored":true},
			{"id":3,"year":2001,"monitored":false},{"id":4,"monitored":true}]
			"""
		let movies = try JSONDecoder().decode([MovieSummary].self, from: Data(json.utf8))
		let preview = try await MovieChoices().visible(movies, search: "", rules: rules)
		#expect(preview.map(\.id) == [1])
	}

	@Test func createAppliesOnlyToInitiatingInstallation() async throws {
		let transport = FilterTransport(["[]", "[]", FilterTransport.item])
		let first = try await load(transport)
		let second = try await load(FilterTransport([list]))
		let existing = try #require(second.items?.first)
		var draft = FilterDraft(nil)
		draft.name = existing.label
		draft.rows = FilterDraft(existing).rows
		#expect(await first.change(draft))
		#expect(first.active == existing)
		#expect(second.active == nil)
		#expect(await transport.methods == ["GET", "GET", "POST"])
	}

	@Test func unsupportedRuleDoesNotPartiallyMatchOrSave() async throws {
		let unsupported = list.replacingOccurrences(of: "contains", with: "futureOperator")
		let transport = FilterTransport([unsupported])
		let model = try await load(transport)
		let filter = try #require(model.items?.first)
		model.apply(filter)
		#expect(model.active == nil)
		var draft = FilterDraft(filter)
		draft.name = "Other"
		#expect(await model.change(draft) == false)
		#expect(await transport.methods == ["GET"])
	}

	@Test func duplicateAtPreflightBlocksCreate() async throws {
		let transport = FilterTransport(["[]", list])
		let model = try await load(transport)
		var draft = FilterDraft(nil)
		draft.name = "  HARBOR Nights "
		#expect(await model.change(draft) == false)
		#expect(draft.conflicts(with: model.items ?? []))
		#expect(await transport.methods == ["GET", "GET"])
	}

	@Test func changedOriginalIsNeverOverwrittenOrDeleted() async throws {
		let transport = FilterTransport([list, list.replacingOccurrences(of: "equal", with: "future")])
		let model = try await load(transport)
		var draft = FilterDraft(try #require(model.items?.first))
		draft.name = "Changed"
		#expect(await model.change(draft) == false)
		#expect(await model.change(draft, deleting: true) == false)
		#expect(await transport.methods == ["GET", "GET"])
	}

	@Test func lostRenameReplyReconcilesByReadingThenDeleteClearsActive() async throws {
		let renamed = list.replacingOccurrences(of: "Harbor nights", with: "Coast")
		let transport = FilterTransport([list, list, nil, renamed, renamed, ""])
		let model = try await load(transport)
		let filter = try #require(model.items?.first)
		model.apply(filter)
		var draft = FilterDraft(filter)
		draft.name = "Coast"
		#expect(await model.change(draft))
		let updated = try #require(model.active)
		#expect(updated.label == "Coast")
		#expect(await model.change(FilterDraft(updated), deleting: true))
		#expect(model.active == nil)
		#expect(await transport.methods == ["GET", "GET", "PUT", "GET", "GET", "DELETE"])
	}

	@Test func lostCreateReplyDoesNotReplayWhenReadFails() async throws {
		let transport = FilterTransport(["[]", "[]", nil, nil])
		let model = try await load(transport)
		var draft = FilterDraft(nil)
		draft.name = "Coast"
		#expect(await model.change(draft) == false)
		#expect(model.problem == .uncertain)
		#expect(await model.change(draft) == false)
		#expect(await transport.methods == ["GET", "GET", "POST", "GET"])
	}
}
