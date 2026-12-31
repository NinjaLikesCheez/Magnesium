import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor PushTransport: RadarrTransport {
	enum Reply: Sendable { case approved, delayed, rejected, rejectedOtherMovie, conflict, lost, malformed }
	let reply: Reply
	private var match: Int?
	func remap(to id: Int?) { match = id }
	private(set) var writes = 0
	nonisolated let cancellation = ActivityRecheckCancellation()
	private(set) var reads: [String] = []

	let queueStatus: String?
	let grabbed: Bool
	let parseTitle: String
	init(
		_ reply: Reply = .approved, match: Int? = 7, queueStatus: String? = nil,
		grabbed: Bool = false, parseTitle: String = "Orbit.HD"
	) {
		self.grabbed = grabbed
		self.parseTitle = parseTitle
		self.queueStatus = queueStatus
		self.reply = reply
		self.match = match
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(url.host == "server.invalid")
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let body: String
		var status = 200
		switch (request.httpMethod, url.path) {
		case ("GET", "/movies/api/v3/parse"):
			reads.append("parse")
			#expect(url.query?.removingPercentEncoding == "title=\(parseTitle)")
			body = match.map { id in
				"""
				{"title":"\(parseTitle)","movie":{"id":\(id),"title":"Orbit","year":2026},
				 "parsedMovieInfo":{"quality":{"quality":{"id":4,"name":"HD"}}}}
				"""
			} ?? #"{"title":"Orbit.HD"}"#
		case ("POST", "/movies/api/v3/release/push"):
			writes += 1
			if reply == .lost { throw URLError(.timedOut) }
			if reply == .conflict { status = 409 }
			let rejected = reply == .rejected || reply == .rejectedOtherMovie
			body = reply == .malformed ? "[]" : """
				[{"title":"Orbit.HD","protocol":"torrent","downloadUrl":"https://source.invalid/item",
				 "mappedMovieId":\(reply == .rejectedOtherMovie ? 8 : 7),"approved":\(reply == .approved),"rejected":\(rejected),
				 "temporarilyRejected":\(reply == .delayed)}]
				"""
		case ("GET", "/movies/api/v3/queue"), ("GET", "/movies/api/v3/history"):
			if url.lastPathComponent == "queue" { await cancellation.fireQueue() }
			reads.append(url.lastPathComponent)
			if url.lastPathComponent == "history" {
				await cancellation.fire()
				#expect(url.query?.contains("movieIds=7") == true)
			}
			if url.lastPathComponent == "history", grabbed {
				body = """
					{"page":1,"pageSize":50,"totalRecords":1,"records":[
					{"id":2,"movieId":7,"sourceTitle":"Orbit.HD","eventType":"grabbed"}]}
					"""
			} else if url.lastPathComponent == "queue", let queueStatus {
				body = """
					{"page":1,"pageSize":50,"totalRecords":1,"records":[
					{"id":1,"movieId":7,"title":"Orbit.HD","status":"\(queueStatus)"}]}
					"""
			} else {
				body = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
			}
		default: throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct ReleasePushTests {
	private func session(_ spy: PushTransport) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: spy)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	private func form(_ session: RadarrSession) throws -> ReleasePush.Model {
		let movie = try JSONDecoder().decode(MovieSummary.self, from: Data(#"{"id":7,"title":"Orbit","year":2026}"#.utf8))
		let model = ReleasePush.Model(session: session, movie: movie)
		model.title = "Orbit.HD"
		model.link = "https://source.invalid/item"
		return model
	}

	@Test(arguments: [nil, 8] as [Int?]) func unknownOrDifferentMovieCannotPush(_ match: Int?) async throws {
		let spy = PushTransport(match: match)
		let model = try form(await session(spy))
		await model.parse()
		#expect(model.preview != nil)
		#expect(model.blocker != nil)
		#expect(model.confirmation == nil)
		#expect(await spy.reads == ["parse"])
		#expect(await spy.writes == 0)
	}

	@Test(arguments: ["delay", "downloadClientUnavailable", "downloading"])
	func similarTransferRequiresNonPendingQueueEntry(status: String) async throws {
		let spy = PushTransport(.lost, queueStatus: status)
		let model = try form(await session(spy))
		await model.parse()
		let selection = try #require(model.confirmation)
		await model.submit(selection)
		#expect(model.attempt?.state == .uncertain)
		#expect(model.attempt?.queueMatch == (status == "downloading"))
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func supersededQueueReadIsNotEvidence(cancelReplacement: Bool) async throws {
		let spy = PushTransport(.lost, queueStatus: "downloading", grabbed: true)
		let connection = try await session(spy)
		let model = try form(connection)
		await model.parse()
		let queue = MovieQueue.Model(session: connection)
		await queue.load()
		let selection = try #require(model.confirmation)
		await model.submit(selection)
		let attempt = try #require(model.attempt)
		try #require(attempt.queueMatch == true)
		// Complete a newer load inside the recheck GET, before its response can commit.
		spy.cancellation.onQueue = {
			let replacement = Task { await queue.load() }
			if cancelReplacement {
				spy.cancellation.onQueue = { replacement.cancel() }
			}
			await replacement.value
			#expect(replacement.isCancelled == cancelReplacement)
		}
		await model.checkActivity()
		#expect(spy.cancellation.onQueue == nil)
		#expect(queue.activityItems?.count == 1)
		#expect(attempt.queueMatch == nil)
		#expect(attempt.historyMatch == true)
		#expect(attempt.state == .uncertain)
		#expect(await spy.writes == 1)
	}

	@Test(.timeLimit(.minutes(1))) func cancelledRecheckClearsPushEvidence() async throws {
		let spy = PushTransport(.lost, queueStatus: "downloading", grabbed: true)
		let model = try form(await session(spy))
		await model.parse()
		let selection = try #require(model.confirmation)
		await model.submit(selection)
		let attempt = try #require(model.attempt)
		try #require(attempt.historyMatch == true && attempt.queueMatch == true)

		let recheck = Task { await model.checkActivity() }
		spy.cancellation.onHistory = {
			#expect(attempt.checking)
			#expect(attempt.historyMatch == nil && attempt.queueMatch == nil)
			recheck.cancel()
		}
		await recheck.value
		#expect(recheck.isCancelled)
		#expect(!attempt.checking && attempt.state == .uncertain)
		#expect(attempt.historyMatch == nil && attempt.queueMatch == nil)
		#expect(await spy.writes == 1)
	}

	@Test func canonicallyEquivalentTitleEditRevokesConsent() async throws {
		let spy = PushTransport(parseTitle: "Caf\u{E9}.HD")
		let model = try form(await session(spy))
		model.title = "Caf\u{E9}.HD"
		model.link = "https://source.invalid/item"
		await model.parse()
		let original = try #require(model.confirmation)
		model.title = "Cafe\u{301}.HD"
		#expect(model.title == original.title)
		#expect(!model.title.utf8.elementsEqual(original.title.utf8))
		#expect(model.link.isEmpty)
		#expect(model.preview == nil)
		#expect(model.confirmation == nil)
		await model.submit(original)
		#expect(await spy.writes == 0)
	}

	@Test func pastedLinksNeverEnterTheParseQuery() async throws {
		let spy = PushTransport()
		let model = try form(await session(spy))
		model.title = model.link
		await model.parse()
		#expect(await spy.reads.isEmpty)
		#expect(model.confirmation == nil)
	}

	@Test func editsAndConnectionChangesInvalidateConsent() async throws {
		let spy = PushTransport()
		let connection = try await session(spy)
		let model = try form(connection)
		await model.parse()
		let original = try #require(model.confirmation)
		model.link = "not a link"
		#expect(model.confirmation == nil)
		model.link = "https://source.invalid/item"
		await model.submit(original)
		let refreshed = try #require(model.confirmation)
		model.title = "Another"
		#expect(model.preview == nil)
		#expect(model.link.isEmpty)
		await model.submit(refreshed)
		model.title = "Orbit.HD"
		await model.parse()
		#expect(model.confirmation == nil)
		model.link = "https://source.invalid/item"
		let current = try #require(model.confirmation)
		connection.invalidateForRemoval(removed: true)
		await model.submit(current)
		#expect(await spy.writes == 0)
	}

	@Test func equivalentMagnetEncodingsCannotReplayAnUncertainPush() async throws {
		let spy = PushTransport(.lost)
		let connection = try await session(spy)
		let original = try form(connection)
		let duplicate = try form(connection)
		original.link = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
		duplicate.link = "magnet:?xt=urn:btih:AERUKZ4JVPG66AJDIVTYTK6N54ASGRLH&dn=Orbit"
		await original.parse()
		await duplicate.parse()
		let first = try #require(original.confirmation)
		let second = try #require(duplicate.confirmation)
		await original.submit(first)
		await duplicate.submit(second)
		let attempt = try #require(original.attempt)
		#expect(duplicate.attempt === attempt)
		#expect(await spy.writes == 1)
		let distinct = try form(connection)
		distinct.link = "magnet:?xt=urn:btih:AERUKZ4JVPG66AJDIVTYTK6N54ASGRLI"
		await distinct.parse()
		#expect(distinct.confirmation != nil)
	}

	@Test(arguments: [PushTransport.Reply.approved, .lost, .malformed, .delayed, .rejectedOtherMovie])
	private func emptyActivityIsNotFailureOrPermissionToReplay(_ reply: PushTransport.Reply) async throws {
		let spy = PushTransport(reply)
		let connection = try await session(spy)
		let model = try form(connection)
		let duplicate = try form(connection)
		await model.parse()
		await duplicate.parse()
		let selection = try #require(model.confirmation)
		let second = try #require(duplicate.confirmation)
		await model.submit(selection)
		await duplicate.submit(second)
		await model.submit(selection)
		let attempt = try #require(model.attempt)
		#expect(attempt.state == (reply == .approved ? .approved : reply == .delayed ? .delayed : .uncertain))
		#expect(attempt.queueMatch == false)
		#expect(attempt.historyMatch == false)
		let reopened = try form(connection)
		#expect(reopened.confirmation == nil)
		#expect(reopened.attempt === attempt)
		await reopened.checkActivity()
		#expect(await spy.writes == 1)
		#expect(await spy.reads.filter { $0 == "queue" }.count == 2)
		let separate = try form(await session(spy))
		await separate.parse()
		#expect(separate.confirmation != nil)
	}

	@Test(arguments: [PushTransport.Reply.rejected, .conflict])
	private func refusalNeedsNewReview(_ reply: PushTransport.Reply) async throws {
		let spy = PushTransport(reply)
		let model = try form(await session(spy))
		await model.parse()
		let choice = try #require(model.confirmation)
		await model.submit(choice)
		#expect(model.problem == (reply == .conflict ? .conflict : .rejected))
		#expect(model.confirmation == nil)
		await model.submit(choice)
		#expect(await spy.writes == 1)
	}
}

extension ReleasePushTests {
	@Test(arguments: [nil, 8] as [Int?])
	func changedMappingRevokesConfirmation(_ replacement: Int?) async throws {
		let spy = PushTransport()
		let model = try form(await session(spy))
		await model.parse()
		let selection = try #require(model.confirmation)
		await spy.remap(to: replacement)
		await model.submit(selection)
		#expect(model.preview == nil)
		#expect(model.attempt == nil)
		#expect(model.confirmation == nil)
		#expect(model.problem != nil)
		await spy.remap(to: 7)
		await model.submit(selection)
		#expect(await spy.reads == ["parse", "parse"])
		#expect(await spy.writes == 0)
		await model.parse()
		let renewed = try #require(model.confirmation)
		#expect(renewed.id != selection.id)
		await model.submit(renewed)
		#expect(await spy.writes == 1)
	}
}
