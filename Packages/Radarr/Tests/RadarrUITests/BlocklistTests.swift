import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor BlocklistTransport: RadarrTransport {
	private var reads: [String?]
	private let loseReply: Bool
	private(set) var writes: [[Int]] = []

	init(_ reads: [String?], loseReply: Bool = false) {
		self.reads = reads
		self.loseReply = loseReply
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let body: String
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if request.httpMethod == "DELETE" {
			if let data = request.httpBody {
				let payload = try JSONDecoder().decode([String: [Int]].self, from: data)
				writes.append(try #require(payload["ids"]))
			} else {
				writes.append([try #require(Int(url.lastPathComponent))])
			}
			if loseReply { throw URLError(.timedOut) }
			body = "{}"
		} else {
			guard !reads.isEmpty, let next = reads.removeFirst() else { throw URLError(.timedOut) }
			body = next
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@MainActor @Suite struct BlocklistTests {
	private let dawn = #"{"id":9,"movieId":7,"movie":{"id":7,"title":"Dawn"},"sourceTitle":"Dawn HD"}"#
	private let other = #"{"id":8,"movieId":7,"movie":{"id":6},"sourceTitle":"Dawn SD"}"#
	private let harbor = #"{"id":3,"sourceTitle":"Harbor"}"#

	private func page(_ rows: [String], number: Int = 1, total: Int? = nil) -> String {
		"""
		{"page":\(number),"pageSize":2,"totalRecords":\(total ?? rows.count),"records":[\(rows.joined(separator: ","))]}
		"""
	}

	private func model(_ transport: BlocklistTransport, movieID: Int? = nil) async throws -> MovieBlocklist.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return MovieBlocklist.Model(session: session, movieID: movieID, pageSize: 2)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [MovieBlocklist.Scope.one(9), .selected, .all])
	func changedAtCredentialsIsNotSent(scope: MovieBlocklist.Scope) async throws {
		let transport = BlocklistTransport([page([dawn]), page([dawn])])
		let list = try await model(transport)
		await list.load()
		list.toggle(9)
		let review = try #require(list.review(scope))
		let changes = list.session.blocklistChanges
		let replacement = UUID()
		list.session.mutationCredentialWait = {
			await MainActor.run { changes.revision = replacement }
		}
		defer { list.session.mutationCredentialWait = nil }
		await list.confirm(review)
		#expect(changes.revision == replacement)
		#expect(await transport.writes.isEmpty)
		#expect(list.changed && list.stale)
		#expect(!list.busy && !list.uncertain)
		#expect(list.requestedCount == 0 && list.remaining == nil)
		#expect(list.problem == nil)
	}

	@Test func filteredSelectionAndPartialBulkReadBack() async throws {
		let initial = [page([dawn, other], total: 3), page([harbor], number: 2, total: 3)]
		let transport = BlocklistTransport(initial + initial + [page([other, harbor])])
		let list = try await model(transport)
		await list.load()
		#expect(list.visible.first?.linkedMovieID == 7)
		#expect(list.visible.last?.linkedMovieID == nil)
		list.toggle(3)
		list.filter = "Dawn"
		#expect(list.selection.isEmpty)
		#expect(list.visible.last?.linkedMovieID == nil)
		list.toggle(9)
		list.toggle(8)
		let review = try #require(list.review(.selected))
		#expect(review.rows.map(\.id) == [9, 8])
		#expect(list.review(.all)?.rows.map(\.id) == [9, 8, 3])
		await list.confirm(review)
		await list.confirm(review)
		#expect(await transport.writes == [[8, 9]])
		#expect(list.remaining == [8])
		#expect(list.visible.map(\.id) == [8])
	}

	@Test func changedTargetOrNewGlobalEntryStopsClear() async throws {
		let transport = BlocklistTransport([page([dawn]), page([dawn, harbor]), page([other, harbor])])
		let list = try await model(transport)
		await list.load()
		let all = try #require(list.review(.all))
		await list.confirm(all)
		#expect(list.changed)
		let single = try #require(list.review(.one(9)))
		await list.confirm(single)
		#expect(list.changed)
		#expect(await transport.writes.isEmpty)
	}

	@Test func lostReplyAndInterruptedVerificationNeverReplay() async throws {
		let rows = "[\(dawn)]"
		let transport = BlocklistTransport([rows, rows, nil, "[]"], loseReply: true)
		let list = try await model(transport, movieID: 7)
		await list.load()
		#expect(list.review(.all) == nil)
		let single = try #require(list.review(.one(9)))
		await list.confirm(single)
		#expect(list.stale && list.uncertain)
		#expect(list.remaining == nil)
		#expect(list.review(.one(9)) == nil)
		await list.load()
		await list.confirm(single)
		#expect(list.remaining == [])
		#expect(list.visible.isEmpty)
		#expect(await transport.writes == [[9]])
	}

	@Test func changedSecondTargetDoesNotInheritUncertainRemoval() async throws {
		let initial = page([dawn, harbor])
		let updated = page([dawn])
		let transport = BlocklistTransport([initial, initial, initial, updated, updated], loseReply: true)
		let list = try await model(transport)
		await list.load()
		let first = try #require(list.review(.one(9)))
		await list.confirm(first)
		#expect(list.uncertain)
		#expect(list.remaining == [9])

		let second = try #require(list.review(.one(3)))
		await list.confirm(second)
		#expect(list.changed)
		#expect(!list.uncertain)
		#expect(list.requestedCount == 0)
		#expect(list.remaining == nil)
		#expect(list.visible.map(\.id) == [9])

		await list.confirm(first)
		await list.confirm(second)
		await list.load()
		#expect(!list.stale)
		#expect(list.remaining == nil)
		#expect(await transport.writes == [[9]])
	}

	@Test func clearIncludesHiddenRowsButNotLaterAdditions() async throws {
		let initial = page([dawn, harbor])
		let transport = BlocklistTransport([initial, initial, page([other])])
		let list = try await model(transport)
		await list.load()
		list.filter = "Dawn"
		let review = try #require(list.review(.all))
		await list.confirm(review)
		#expect(await transport.writes == [[3, 9]])
		#expect(list.remaining == [])
		#expect(list.items?.map(\.id) == [8])
	}

	@Test func invalidatedReviewCannotWriteToReplacementConnection() async throws {
		let transport = BlocklistTransport([page([dawn]), page([dawn])])
		let list = try await model(transport)
		await list.load()
		let review = try #require(list.review(.one(9)))
		let editor = ConnectionForm.Model(session: list.session)
		editor.address = "https://replacement.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		await list.confirm(review)
		#expect(list.stale)
		#expect(await transport.writes.isEmpty)
	}

	@Test func incompleteRefreshCannotAuthorizeClear() async throws {
		let transport = BlocklistTransport([page([dawn]), page([dawn, other], total: 3), page([dawn], number: 2, total: 3)])
		let list = try await model(transport)
		await list.load()
		let review = try #require(list.review(.all))
		await list.load()
		#expect(list.stale)
		#expect(list.visible.map(\.id) == [9])
		await list.confirm(review)
		#expect(await transport.writes.isEmpty)
	}
}
