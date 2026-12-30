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
	private var gate: AsyncStream<Void>?
	private var statusCodes: [Int]
	private(set) var methods: [String] = []

	func suspendNext(until gate: AsyncStream<Void>) { self.gate = gate }

	init(_ replies: [String?], statusCodes: [Int] = []) {
		self.replies = replies
		self.statusCodes = statusCodes
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		#expect(url.path.hasPrefix("/movies/api/v3/customfilter"))
		methods.append(try #require(request.httpMethod))
		try #require(!replies.isEmpty)
		guard let reply = replies.removeFirst() else { throw URLError(.timedOut) }
		if let gate {
			self.gate = nil
			for await _ in gate { break }
		}
		let status = statusCodes.isEmpty ? 200 : statusCodes.removeFirst()
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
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

	@Test func cancelledSheetRefreshCannotApplyCachedDeletedFilter() async throws {
		let transport = FilterTransport([list, "[]", "[]"])
		let model = try await load(transport)
		let cached = try #require(model.items?.first)
		let gate = AsyncStream<Void>.makeStream()
		await transport.suspendNext(until: gate.stream)
		let refresh = Task { await model.refresh() }
		defer { refresh.cancel(); gate.continuation.finish() }
		let deadline = ContinuousClock.now + .seconds(5)
		while await transport.methods.count < 2, ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		try #require(await transport.methods == ["GET", "GET"])
		try #require(model.loading)
		model.apply(cached)
		#expect(model.active == nil)
		refresh.cancel()
		gate.continuation.finish()
		await refresh.value
		#expect(!model.loading)
		#expect(model.problem == nil)
		model.apply(cached)
		#expect(model.active == nil)
		await model.refresh()
		#expect(model.items == [])
		#expect(!model.unavailable)
	}

	@Test func staleSnapshotRetainsSelectionUntilConfirmedRemoval() async throws {
		let model = try await load(FilterTransport([list, nil, "[]"]))
		let selected = try #require(model.items?.first)
		model.apply(selected)
		await model.refresh()
		#expect(model.active == selected)
		#expect(model.stale)
		#expect(model.problem == .load)
		#expect(!model.canApply(selected))
		await model.refresh()
		#expect(model.active == nil)
		#expect(!model.stale)
		#expect(model.unavailable)
	}

	@Test(arguments: [404, 405]) func unsupportedFiltersRemainVisibleAfterPanelDismissal(status: Int) async throws {
		let model = try await load(FilterTransport(["", list], statusCodes: [status]))
		#expect(model.problem == .unsupported)
		model.problem = nil
		#expect(model.unsupported)
		#expect(model.items == nil)
		await model.refresh()
		#expect(!model.unsupported)
		#expect(model.items?.count == 1)
	}

	@Test(arguments: [404, 405]) func unsupportedPreflightBlocksCachedChanges(status: Int) async throws {
		let transport = FilterTransport([list, ""], statusCodes: [200, status])
		let model = try await load(transport)
		let cached = try #require(model.items?.first)
		let draft = FilterDraft(cached)
		#expect(await model.change(draft, deleting: true) == false)
		#expect(model.problem == .unsupported)
		#expect(!model.canApply(cached))
		#expect(!model.canChange(draft, deleting: true))
		#expect(await transport.methods == ["GET", "GET"])
	}

	@Test(arguments: [404, 405]) func unsupportedCreateDoesNotRetry(status: Int) async throws {
		let transport = FilterTransport(["[]", "[]", ""], statusCodes: [200, 200, status])
		let model = try await load(transport)
		var draft = FilterDraft(nil)
		draft.name = "Coast"
		#expect(await model.change(draft) == false)
		#expect(model.problem == .unsupported)
		#expect(await transport.methods == ["GET", "GET", "POST"])
	}

	@Test func missingIndividualFilterIsNotAnUnsupportedEndpoint() async throws {
		let transport = FilterTransport([list, list, "", "[]"], statusCodes: [200, 200, 404])
		let model = try await load(transport)
		let cached = try #require(model.items?.first)
		model.apply(cached)
		#expect(await model.change(FilterDraft(cached), deleting: true) == false)
		#expect(model.problem == .conflict)
		#expect(!model.unsupported)
		#expect(!model.canApply(cached))
		await model.refresh()
		#expect(model.active == nil)
		#expect(model.unavailable)
		#expect(await transport.methods == ["GET", "GET", "DELETE", "GET"])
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
