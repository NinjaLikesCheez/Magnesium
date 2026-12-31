import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

// Arm on the main actor before yielding to the recheck. Cancel the caller, not the transport.
@MainActor final class ActivityRecheckCancellation {
	nonisolated init() {}
	var onQueue: (@MainActor () async -> Void)?

	func fireQueue() async {
		let action = onQueue
		onQueue = nil
		await action?()
	}

	var onHistory: (() -> Void)?

	func fire() {
		onHistory?()
		onHistory = nil
	}
}

private actor GrabTransport: RadarrTransport {
	let status: Int
	let duplicate: String?
	private(set) var writes: [Data] = []
	nonisolated let cancellation = ActivityRecheckCancellation()
	private(set) var reads: [String] = []
	private var queueStatus: String
	private var queueGate: AsyncStream<CheckedContinuation<Void, Never>>.Continuation?

	func suspendQueue() -> AsyncStream<CheckedContinuation<Void, Never>> {
		let (stream, continuation) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		queueGate = continuation
		return stream
	}

	init(_ status: Int, duplicate: String? = nil, queueStatus: String = "downloading") {
		self.queueStatus = queueStatus
		self.status = status
		self.duplicate = duplicate
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		var code = 200
		let body: String
		if request.httpMethod == "POST" {
			#expect(url.lastPathComponent == "release")
			let data = try #require(request.httpBody)
			writes.append(data)
			if status == 0 { throw URLError(.timedOut) }
			code = status
			body = try #require(String(data: data, encoding: .utf8))
		} else {
			#expect(request.httpMethod == "GET")
			reads.append(url.lastPathComponent)
			switch url.lastPathComponent {
			case "release":
				let match = url.query == "movieId=8" ? 8 : 7
				let extra = url.query == nil ? "" : duplicate.map { ",\($0)" } ?? ""
				body = """
					[{"guid":"r","indexerId":1,"title":"Orbit","indexer":"North","approved":true,"mappedMovieId":\(match),
					  "quality":{"quality":{"id":4}},"languages":[{"id":1}]},
					 {"guid":"r","indexerId":2,"title":"Orbit","indexer":"South","rejected":true}\(extra)]
					"""
			case "movie": body = #"[{"id":7,"title":"Orbit","year":2000},{"id":8,"title":"Orbit","year":2026}]"#
			case "queue":
				await cancellation.fireQueue()
				let status = queueStatus
				if let gate = queueGate {
					queueGate = nil
					queueStatus = "downloading"
					await withCheckedContinuation { continuation in
						gate.yield(continuation)
						gate.finish()
					}
				}
				body = """
					{"page":1,"pageSize":50,"totalRecords":1,"records":[
					{"id":1,"movieId":8,"title":"Orbit","indexer":"North","status":"\(status)"}]}
					"""
			case "history":
				await cancellation.fire()
				#expect(url.query?.contains("movieIds=8") == true)
				body = """
					{"page":1,"pageSize":50,"totalRecords":1,"records":[
					{"id":2,"movieId":8,"sourceTitle":"Orbit","eventType":"grabbed","data":{"Guid":"r","IndexerId":"2"}}]}
					"""
			default: throw URLError(.unsupportedURL)
			}
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct ReleaseReviewTests {
	private func session(_ transport: GrabTransport) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	private func select(_ browser: ReleaseBrowser.Model) async throws -> ReleaseReview.Model {
		browser.selected = browser.items?.last?.id
		let review = try #require(browser.review)
		await review.loadMovies()
		return review
	}

	@Test func grabDuringQueuePreflightDefersActivityWithoutUsingTheOldSnapshot() async throws {
		let spy = GrabTransport(200, queueStatus: "delay")
		let connection = try await session(spy)
		let queue = MovieQueue.Model(session: connection)
		await queue.load()
		let action = QueueReview(queue: queue, rows: try #require(queue.items))
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.movie(8))
		browser.selected = browser.items?.first?.id
		let review = try #require(browser.review)
		await review.loadMovies()
		let confirmation = try #require(review.confirmation)
		var suspended = await spy.suspendQueue().makeAsyncIterator()
		let submission = Task { await action.confirm(.grab, selection: [1]) }
		let response = try #require(await suspended.next())
		await review.submit(confirmation)
		await review.checkActivity()
		#expect(review.attempt?.state == .accepted)
		#expect(review.attempt?.queueMatch == nil)
		#expect(await spy.reads.filter { $0 == "queue" }.count == 2)
		response.resume()
		await submission.value
		#expect(action.reply == .none)
		#expect(queue.items?.first?.status == "downloading")
		#expect(await spy.reads.filter { $0 == "queue" }.count == 3)
		#expect(await spy.writes.count == 1)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func supersededQueueReadIsNotEvidence(cancelReplacement: Bool) async throws {
		let spy = GrabTransport(0)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.rss)
		let model = try await select(browser)
		model.movieID = 8
		model.overrideRejection = true
		let queue = MovieQueue.Model(session: connection)
		await queue.load()
		let selection = try #require(model.confirmation)
		await model.submit(selection)
		let attempt = try #require(model.attempt)
		try #require(attempt.queueMatch == false)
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
		#expect(await spy.writes.count == 1)
	}

	@Test(.timeLimit(.minutes(1))) func cancelledRecheckClearsGrabEvidence() async throws {
		let spy = GrabTransport(0)
		let browser = ReleaseBrowser.Model(session: try await session(spy))
		await browser.load(.rss)
		let review = try await select(browser)
		review.movieID = 8
		review.overrideRejection = true
		let selection = try #require(review.confirmation)
		await review.submit(selection)
		let attempt = try #require(review.attempt)
		try #require(attempt.historyMatch == true && attempt.queueMatch == false)

		let recheck = Task { await review.checkActivity() }
		spy.cancellation.onHistory = {
			#expect(attempt.checking)
			#expect(attempt.historyMatch == nil && attempt.queueMatch == nil)
			recheck.cancel()
		}
		await recheck.value
		#expect(recheck.isCancelled)
		#expect(!attempt.checking && attempt.state == .uncertain)
		#expect(attempt.historyMatch == nil && attempt.queueMatch == nil)
		#expect(await spy.writes.count == 1)
	}

	@Test(arguments: ["delay", "downloadClientUnavailable", "downloading"])
	func similarTransferRequiresNonPendingQueueEntry(status: String) async throws {
		let spy = GrabTransport(0, queueStatus: status)
		let browser = ReleaseBrowser.Model(session: try await session(spy))
		await browser.load(.movie(8))
		browser.selected = browser.items?.first?.id
		let review = try #require(browser.review)
		await review.loadMovies()
		let confirmation = try #require(review.confirmation)
		await review.submit(confirmation)
		#expect(review.attempt?.state == .uncertain)
		#expect(review.attempt?.queueMatch == (status == "downloading"))
	}

	@Test(arguments: [0, 200]) func unmatchedRequiresChoiceOverrideAndSingleConfirmation(status: Int) async throws {
		let spy = GrabTransport(status)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.rss)
		let review = try await select(browser)
		#expect(review.movieID == nil)
		#expect(review.confirmation == nil)
		review.movieID = 8
		#expect(review.confirmation == nil)
		review.overrideRejection = true
		let confirmation = try #require(review.confirmation)
		#expect(confirmation.movie.contains("2026"))
		review.movieID = 7
		await review.submit(confirmation)
		#expect(await spy.writes.isEmpty)
		review.movieID = 8
		review.overrideRejection = true
		let current = try #require(review.confirmation)
		await review.submit(current)
		await review.submit(current)
		#expect(review.attempt?.state == (status == 0 ? .uncertain : .accepted))
		#expect(review.attempt?.queueMatch == false)
		#expect(review.attempt?.historyMatch == true)
		#expect(await spy.reads.suffix(2).sorted() == ["history", "queue"])
		let other = ReleaseBrowser.Model(session: connection)
		await other.load(.movie(8))
		let reopened = try await select(other)
		#expect(reopened.confirmation == nil)
		await reopened.checkActivity()
		#expect(await spy.writes.count == 1)
		let data = try #require(await spy.writes.first)
		let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(fields["indexerId"] as? Int == 2)
		#expect(fields["movieId"] as? Int == 8)
		#expect(fields["shouldOverride"] == nil)
	}

	@Test func conflictingSearchCannotConfirmOrReplayThePreviousMatch() async throws {
		let spy = GrabTransport(200, duplicate: #"{"guid":"r","indexerId":1,"mappedMovieId":8}"#)
		let browser = ReleaseBrowser.Model(session: try await session(spy))
		await browser.load(.rss)
		browser.selected = browser.items?.first?.id
		let original = try #require(browser.review)
		await original.loadMovies()
		let pending = try #require(original.confirmation)
		#expect(pending.movieID == 7)

		await browser.load(.movie(7))
		browser.selected = original.row.id
		await browser.review?.loadMovies()
		#expect(browser.review?.confirmation == nil)
		await original.submit(pending)
		await browser.review?.submit(pending)
		#expect(await spy.writes.isEmpty)

		let other = try await select(browser)
		#expect(other.row.indexerId == 2)
		other.movieID = 8
		other.overrideRejection = true
		let choice = try #require(other.confirmation)
		await other.submit(choice)
		await other.submit(choice)
		#expect(await spy.writes.count == 1)
	}

	@Test func replacementSearchInvalidatesAnotherBrowsersConfirmation() async throws {
		let spy = GrabTransport(409)
		let connection = try await session(spy)
		let feed = ReleaseBrowser.Model(session: connection)
		await feed.load(.rss)
		feed.selected = feed.items?.first?.id
		let retained = try #require(feed.review)
		await retained.loadMovies()
		let pending = try #require(retained.confirmation)
		#expect(pending.movieID == 7)

		let search = ReleaseBrowser.Model(session: connection)
		await search.load(.movie(8))
		#expect(search.items?.first?.id == retained.row.id)
		#expect(search.items?.first?.mappedMovieId == 8)
		#expect(retained.expired)
		await retained.submit(pending)
		#expect(await spy.writes.isEmpty)
		#expect(search.selected == nil)
		search.selected = search.items?.first?.id
		let fresh = try #require(search.review)
		await fresh.loadMovies()
		await fresh.submit(pending)
		#expect(fresh.confirmation?.movieID == 8)
		#expect(await spy.writes.isEmpty)
	}

	@Test(arguments: [true, false]) func failedCorrectionRequiresNewSearchAndChoice(mapped: Bool) async throws {
		let spy = GrabTransport(409)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.rss)
		let key = try #require(mapped ? browser.items?.first?.id : browser.items?.last?.id)
		browser.selected = key
		let review = try #require(browser.review)
		await review.loadMovies()
		review.movieID = 8
		review.overrideRejection = !mapped
		let pending = try #require(review.confirmation)
		await review.submit(pending)
		#expect(review.problem == .grabRejected)
		#expect(review.expired)

		browser.selected = key
		let reopened = try #require(browser.review)
		await reopened.loadMovies()
		reopened.movieID = 7
		reopened.overrideRejection = !mapped
		#expect(reopened.confirmation == nil)
		if let unsafe = reopened.confirmation { await reopened.submit(unsafe) }
		await reopened.searchAgain()
		#expect(browser.selected == nil)
		browser.selected = key
		let fresh = try #require(browser.review)
		await fresh.loadMovies()
		#expect(!fresh.expired && !fresh.overrideRejection)
		#expect(fresh.movieID == (mapped ? 7 : nil))
		await fresh.submit(pending)
		#expect(await spy.writes.count == 1)
		#expect(await spy.reads.filter { $0 == "release" }.count == 2)
	}

	@Test func conflictIsNotReportedAsAnExpiredCacheOrRetried() async throws {
		let spy = GrabTransport(409)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.movie(7))
		browser.selected = browser.items?.first?.id
		let review = try #require(browser.review)
		await review.loadMovies()
		let selection = try #require(review.confirmation)
		#expect(selection.movieID == 7)
		#expect(!selection.overriding)
		await review.submit(selection)
		#expect(review.problem == .grabRejected)
		#expect(!review.expired)
		await review.submit(selection)
		#expect(await spy.writes.count == 1)
	}

	@Test func expiredRequiresFreshSearchReselectionAndNewConfirmation() async throws {
		let spy = GrabTransport(404)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.rss)
		let review = try await select(browser)
		review.movieID = 8
		review.overrideRejection = true
		let original = try #require(review.confirmation)
		await review.submit(original)
		#expect(review.expired)
		#expect(try await select(browser).expired)
		await browser.searchAgain()
		#expect(browser.selected == nil)
		let fresh = try await select(browser)
		#expect(fresh.movieID == nil && !fresh.overrideRejection)
		fresh.movieID = 8
		fresh.overrideRejection = true
		await fresh.submit(original)
		#expect(fresh.confirmation != nil)
		let pending = try #require(fresh.confirmation)
		connection.invalidateForRemoval(removed: true)
		await fresh.submit(pending)
		#expect(await spy.writes.count == 1)
		#expect(await spy.reads.filter { $0 == "release" }.count == 2)
	}
}
