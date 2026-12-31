import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor CommandSpy: RadarrTransport {
	enum Reply: Sendable {
		case status(String, result: String = "unknown", movieIDs: [Int] = [5])
		case http(Int), timeout, emptyPage, pendingPage
		case queuedMissingSearch
	}

	private var replies: [Reply]
	private(set) var calls: [String] = []
	private(set) var submissions: [Data] = []
	private let pause: (@Sendable () async -> Void)?
	private let pauseAt: Int

	init(_ replies: [Reply], pauseAt: Int = 1, pause: (@Sendable () async -> Void)? = nil) {
		self.replies = replies
		self.pauseAt = pauseAt
		self.pause = pause
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if request.httpMethod == "POST" { submissions.append(try #require(request.httpBody)) }
		calls.append("\(request.httpMethod ?? "") \(url.lastPathComponent)")
		// The removed command's stale row can be probed in either dictionary order.
		let stale = request.httpMethod == "GET" && url.lastPathComponent == "8"
		try #require(stale || !replies.isEmpty)
		let reply = stale ? .queuedMissingSearch : replies.removeFirst()
		if calls.count == pauseAt { await pause?() }
		let code: Int
		let body: String
		switch reply {
		case .pendingPage:
			code = 200
			body = #"""
			{"page":1,"pageSize":50,"totalRecords":1,"records":[{"id":1,"movieId":5,"status":"delay"}]}
			"""#
		case .emptyPage:
			code = 200
			body = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		case .timeout: throw URLError(.timedOut)
		case .queuedMissingSearch:
			code = request.httpMethod == "POST" ? 201 : 200
			body = #"{"name":"MissingMoviesSearch","id":8,"status":"queued"}"#
		case .http(let value):
			code = value
			body = ""
		case .status(let status, let result, let movieIDs):
			code = request.httpMethod == "POST" ? 201 : 200
			body = #"""
			{"name":"MoviesSearch","id":7,"status":"\#(status)","result":"\#(result)","body":{"movieIds":\#(movieIDs)}}
			"""#
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

struct ManualTick: Sendable {
	let ticks = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()

	func wait() async {
		await withCheckedContinuation { ticks.continuation.yield($0) }
	}

	func next() async throws -> CheckedContinuation<Void, Never> {
		var iterator = ticks.stream.makeAsyncIterator()
		return try #require(await iterator.next())
	}
}

@Suite @MainActor struct CommandJobsTests {
	private let request = CommandRequest.moviesSearch([5])

	private func configured(_ spy: CommandSpy) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: spy)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	@Test func previewOnlyWritesOnConfirmationAndCompletionDoesNotPromiseADownload() async throws {
		let spy = CommandSpy([.status("completed")])
		let session = try await configured(spy)
		let detail = MovieDetail.Model(id: 5, session: session)
		let preview = try #require(detail.search)
		#expect(await spy.calls.isEmpty)
		let revision = session.commands.refreshID
		await preview.confirm()
		await preview.confirm()
		let data = try #require(await spy.submissions.first)
		let payload = try JSONSerialization.jsonObject(with: data) as? NSDictionary
		#expect(payload == ["name": "MoviesSearch", "movieIds": [5]] as NSDictionary)
		#expect(await spy.calls == ["POST command"])
		let completed = try #require(session.commands.jobs[request])
		#expect(completed.state == .completed)
		#expect(completed.statusText.contains("no download"))
		#expect(session.commands.refreshID != revision)
	}

	@Test func sameTitleSearchKeepsYearAndRadarrIDThroughCancellationPreview() async throws {
		let spy = CommandSpy([.status("queued", movieIDs: [4, 9])])
		let session = try await configured(spy)
		let data = Data(#"[{"id":4,"title":"Orbit","year":1980},{"id":9,"title":"Orbit","year":2024}]"#.utf8)
		let movies = try JSONDecoder().decode([MovieSummary].self, from: data)
		let search = try #require(AutomaticSearch(.movies([4, 9]), commands: session.commands, movies: movies))
		#expect(search.movies == ["Orbit (1980) · Movie #4", "Orbit (2024) · Movie #9"])
		await search.confirm()
		let job = try #require(session.commands.jobs[search.request])
		#expect(job.canCancel)
		#expect(session.commands.searchJobs == [job])
		#expect(job.movies == search.movies)
		#expect(job.cancellationScope == "2 movies: Orbit (1980) · Movie #4, Orbit (2024) · Movie #9")
		let missing = try #require(AutomaticSearch(.movies([5]), commands: session.commands, movies: movies))
		#expect(missing.movies == ["Movie #5"])
	}

	@Test func confirmedScopesSendOnlyTheirOwnIDsAndUncertainDismissalIsLocal() async throws {
		let spy = CommandSpy([.timeout, .timeout, .timeout])
		let session = try await configured(spy)
		let jobs = session.commands
		#expect(AutomaticSearch(.movies([]), commands: jobs) == nil)
		let cases: [(WantedMovies.SearchScope, NSDictionary)] = [
			(.movies([9, 4]), ["name": "MoviesSearch", "movieIds": [4, 9]]),
			(.entireList(.missing), ["name": "MissingMoviesSearch"]),
			(.entireList(.cutoff), ["name": "CutoffUnmetMoviesSearch"]),
		]
		for (scope, expected) in cases {
			let search = try #require(AutomaticSearch(scope, commands: jobs))
			await search.confirm()
			let data = try #require(await spy.submissions.last)
			let payload = try JSONSerialization.jsonObject(with: data) as? NSDictionary
			#expect(payload == expected)
			let job = try #require(jobs.jobs[search.request])
			#expect(job.state == .submissionUncertain)
			#expect(!job.canCancel)
			jobs.dismiss(job)
			#expect(jobs.jobs.isEmpty)
		}
		#expect(await spy.calls == ["POST command", "POST command", "POST command"])
	}

	@Test func lostCancellationStaysDismissibleAfterTemporaryDisappearance() async throws {
		let spy = CommandSpy([.status("queued"), .timeout, .http(404), .status("queued")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		await jobs.cancel(queued)
		let vanished = try #require(jobs.jobs[request])
		#expect(vanished.state == .vanished)
		await jobs.reconcile(vanished)
		let stale = try #require(jobs.jobs[request])
		#expect(stale.state == .cancellationUncertain)
		#expect(stale.canDismiss && !stale.canCancel)
	}

	@Test func dismissingUnsubmittedQueueReviewDrainsCommandRefresh() async throws {
		let tick = ManualTick()
		let spy = CommandSpy([.pendingPage, .status("completed"), .emptyPage], pauseAt: 2, pause: tick.wait)
		let session = try await configured(spy)
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let presentation = MovieQueue.Presentation()
		let command = Task {
			defer { tick.ticks.continuation.finish() }
			await session.commands.submit(request)
		}
		let response = try await tick.next()
		presentation.review = QueueReview(queue: queue, rows: queue.items ?? [])
		response.resume()
		await command.value
		#expect(presentation.refreshID(for: queue) == nil)
		#expect(queue.needsSearchRefresh)
		presentation.review = nil
		#expect(presentation.refreshID(for: queue) == session.commands.refreshID)
		await queue.refreshAfterSearch()
		#expect(queue.activityItems?.isEmpty == true)
		#expect(await spy.calls == ["GET queue", "POST command", "GET queue"])
	}

	@Test func completionWithNoResultsRefreshesCachedListsOnce() async throws {
		let spy = CommandSpy([.emptyPage, .emptyPage, .status("completed"), .emptyPage, .emptyPage])
		let session = try await configured(spy)
		let wanted = WantedMovies.Model(session: session)
		let queue = MovieQueue.Model(session: session)
		await wanted.load()
		await queue.load()
		await session.commands.submit(request)
		for _ in 0..<2 {
			await wanted.refreshAfterSearch()
			await queue.refreshAfterSearch()
		}
		#expect(wanted.movies?.isEmpty == true)
		#expect(queue.items?.isEmpty == true)
		#expect(await spy.calls == ["GET missing", "GET queue", "POST command", "GET missing", "GET queue"])
	}

	@Test(arguments: [true, false])
	func searchCompletingDuringQueuePreflightPreventsSubmission(entryPresent: Bool) async throws {
		let tick = ManualTick()
		let spy = CommandSpy(
			[.pendingPage, entryPresent ? .pendingPage : .emptyPage, .status("completed"), .emptyPage],
			pauseAt: 2, pause: tick.wait)
		let session = try await configured(spy)
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let submission = Task {
			defer { tick.ticks.continuation.finish() }
			await review.confirm(.remove(.init()), selection: [1])
		}
		let response = try await tick.next()
		await session.commands.submit(request)
		await queue.refreshAfterSearch()
		#expect(queue.needsSearchRefresh)
		#expect(await spy.calls == ["GET queue", "GET queue", "POST command"])
		response.resume()
		await submission.value
		#expect(review.results == [1: .notSent])
		#expect(review.reply == .none)
		#expect(queue.items?.isEmpty == true)
		#expect(!queue.needsSearchRefresh)
		await queue.refreshAfterSearch()
		#expect(await spy.calls == ["GET queue", "GET queue", "POST command", "GET queue"])
	}

	@Test(arguments: [RadarrEvent.queue, .movie], [false, true])
	func eventDuringQueueSnapshotCannotAuthorizeOrReconcile(event: RadarrEvent, afterWrite: Bool) async throws {
		let tick = ManualTick()
		let spy = CommandSpy(
			afterWrite ? [.pendingPage, .pendingPage, .http(200), .emptyPage] : [.pendingPage, .pendingPage],
			pauseAt: afterWrite ? 4 : 2, pause: tick.wait)
		let session = try await configured(spy)
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let submission = Task {
			defer { tick.ticks.continuation.finish() }
			await review.confirm(.remove(.init()), selection: [1])
		}
		let response = try await tick.next()
		session.recordActivity(event)
		response.resume()
		await submission.value
		#expect(review.results == [1: afterWrite ? .unknown : .notSent])
		#expect(review.reply == (afterWrite ? .accepted : .none))
		#expect(queue.items?.map(\.id) == [1])
		#expect(queue.activityItems == nil)
		#expect(await spy.calls.filter { $0 == "DELETE 1" }.count == (afterWrite ? 1 : 0))
	}

	@Test func searchCompletingDuringQueueReconciliationLeavesOutcomeUnknown() async throws {
		let tick = ManualTick()
		let spy = CommandSpy(
			[.pendingPage, .pendingPage, .http(200), .emptyPage, .status("completed"), .pendingPage],
			pauseAt: 4, pause: tick.wait)
		let session = try await configured(spy)
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let submission = Task {
			defer { tick.ticks.continuation.finish() }
			await review.confirm(.remove(.init()), selection: [1])
		}
		let response = try await tick.next()
		await session.commands.submit(request)
		#expect(queue.needsSearchRefresh)
		response.resume()
		await submission.value

		#expect(review.reply == .accepted)
		#expect(review.results == [1: .unknown])
		#expect(queue.activityItems?.map(\.id) == [1])
		#expect(await spy.calls == ["GET queue", "GET queue", "DELETE 1", "GET queue", "POST command", "GET queue"])
	}

	@Test func duplicateTapAndCancellationDuringSubmissionNeverIssueAnotherWrite() async throws {
		let tick = ManualTick()
		let spy = CommandSpy([.status("queued")], pause: tick.wait)
		let session = try await configured(spy)
		let jobs = session.commands
		let start = Task { await jobs.submit(request) }
		let release = try await tick.next()
		let pending = try #require(jobs.jobs[request])
		#expect(!pending.canCancel)
		await jobs.cancel(pending)
		await jobs.submit(request)
		start.cancel()
		release.resume()
		await start.value
		#expect(jobs.jobs[request]?.state == .queued)
		#expect(await spy.calls == ["POST command"])
	}

	@Test func commandEventsOnlyWakeTrackedReads() async throws {
		let spy = CommandSpy([.status("queued"), .status("completed")])
		let session = try await configured(spy)
		let jobs = session.commands
		jobs.eventsChanged()
		#expect(jobs.observationID == nil)
		await jobs.submit(request)
		let original = try #require(jobs.observationID)
		jobs.eventsChanged()
		#expect(jobs.observationID != original)
		await jobs.observe { throw CancellationError() }
		jobs.eventsChanged()
		#expect(jobs.observationID == nil)
		#expect(jobs.jobs[request]?.state == .completed)
		#expect(await spy.calls == ["POST command", "GET 7"])
	}

	@Test func observationStopsLocallyAndResumeReconcilesByID() async throws {
		let tick = ManualTick()
		let spy = CommandSpy([.status("queued"), .status("started"), .status("completed")])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let observer = Task { await jobs.observe(sleep: tick.wait) }
		let release = try await tick.next()
		let running = try #require(jobs.jobs[request])
		#expect(running.state == .running)
		#expect(!running.canCancel)
		await jobs.cancel(running)
		observer.cancel()
		release.resume()
		await observer.value
		#expect(jobs.refreshID == original)
		await jobs.observe(sleep: tick.wait)
		#expect(jobs.jobs[request]?.state == .completed)
		#expect(jobs.refreshID != original)
		#expect(await spy.calls == ["POST command", "GET 7", "GET 7"])
	}

	@Test func queuedCancellationLosesRaceToStart() async throws {
		let spy = CommandSpy([.status("queued"), .http(409), .status("started")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		#expect(queued.canCancel)
		await jobs.cancel(queued)
		await jobs.cancel(queued)
		#expect(jobs.jobs[request]?.state == .running)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7"])
	}

	@Test func timeoutAfterAcceptanceIsNotReplayedOrGuessedByName() async throws {
		let spy = CommandSpy([.timeout])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		await jobs.observe(sleep: ManualTick().wait)
		await jobs.submit(request)
		#expect(jobs.jobs[request]?.state == .submissionUncertain)
		#expect(await spy.calls == ["POST command"])
	}

	@Test func lostReadRetainsIDAndVanishedIsNotCompletion() async throws {
		let tick = ManualTick()
		let spy = CommandSpy([.status("queued"), .timeout, .http(404)])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let observer = Task { await jobs.observe(sleep: tick.wait) }
		let release = try await tick.next()
		#expect(jobs.jobs[request]?.state == .unavailable)
		release.resume()
		await observer.value
		#expect(jobs.jobs[request]?.state == .vanished)
		#expect(jobs.refreshID == original)
		await jobs.submit(request)
		#expect(await spy.calls == ["POST command", "GET 7", "GET 7"])
	}

	@Test func vanishedRetryTimeoutWakesObservationDespiteRemovedCommand() async throws {
		let spy = CommandSpy([
			.queuedMissingSearch, .http(200), .status("queued"), .http(404), .timeout, .status("completed"),
		])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(.missingMoviesSearch)
		let queued = try #require(jobs.jobs[.missingMoviesSearch])
		await jobs.cancel(queued)
		await jobs.submit(request)
		await jobs.observe { throw CancellationError() }
		let vanished = try #require(jobs.jobs[request])
		try #require(vanished.state == .vanished && !jobs.needsObservation)
		let finishedID = try #require(jobs.observationID)

		await jobs.reconcile(vanished)
		#expect(jobs.jobs[request]?.state == .unavailable)
		#expect(jobs.refreshID == original)
		let restartedID = try #require(jobs.observationID)
		try #require(restartedID != finishedID)
		await jobs.observe { throw CancellationError() }
		#expect(jobs.jobs[request]?.state == .completed)
		#expect(jobs.refreshID != original)
		#expect(jobs.jobs[.missingMoviesSearch]?.removedFromQueueOnly == true)
		let calls = await spy.calls
		#expect(calls.filter { !$0.hasPrefix("GET ") } == ["POST command", "DELETE 8", "POST command"])
		#expect(calls.filter { $0 == "GET 7" }.count == 3)
	}

	@Test func resumedObservationTracksRestartedCommandAfterQueueRemoval() async throws {
		let spy = CommandSpy([.status("queued"), .http(200), .status("started"), .status("completed")])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		await jobs.cancel(queued)
		let removed = try #require(jobs.jobs[request])
		#expect(removed.canDismiss && removed.reservesMovies)
		#expect(!removed.needsObservation && jobs.observationID != nil)
		await jobs.observe { throw CancellationError() }
		let running = try #require(jobs.jobs[request])
		#expect(running.state == .running && running.id == queued.id)
		#expect(running.reservesMovies && !running.canCancel)
		#expect(jobs.refreshID == original)
		await jobs.observe { throw CancellationError() }
		let completed = try #require(jobs.jobs[request])
		#expect(completed.state == .completed && !completed.reservesMovies)
		#expect(jobs.refreshID != original)
		#expect(jobs.observationID == nil)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7"])
	}

	@Test(arguments: [CommandSpy.Reply.status("queued"), .timeout, .http(404)])
	private func removalOnlyProbesOncePerResume(_ reply: CommandSpy.Reply) async throws {
		let spy = CommandSpy([.status("queued"), .http(200), reply, .status("cancelled")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		await jobs.cancel(queued)
		await jobs.observe {
			Issue.record("An inconclusive queue removal probe must not start polling")
			throw CancellationError()
		}
		let removed = try #require(jobs.jobs[request])
		#expect(removed.canDismiss && removed.reservesMovies && !removed.canCancel)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7"])
		await jobs.reconcile(removed)
		let terminal = try #require(jobs.jobs[request])
		#expect(terminal.state == .cancelled && !terminal.reservesMovies)
		#expect(jobs.observationID == nil)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7"])
	}

	@Test func lateReadCannotOverrideConfirmedDeletion() async throws {
		let tick = ManualTick()
		let spy = CommandSpy([.status("queued"), .status("completed"), .http(200)], pauseAt: 2, pause: tick.wait)
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		let read = Task { await jobs.reconcile(queued) }
		let release = try await tick.next()
		await jobs.cancel(queued)
		release.resume()
		await read.value
		#expect(jobs.jobs[request]?.state == .cancelled)
		#expect(jobs.refreshID == original)
		#expect(await spy.calls == ["POST command", "GET 7", "DELETE 7"])
	}

	@Test(arguments: [CommandSpy.Reply.timeout, .http(202), .http(409)])
	private func staleQueueAllowsExplicitLocalDismissal(_ reply: CommandSpy.Reply) async throws {
		let spy = CommandSpy([.status("queued"), reply, .status("queued"), .status("queued"), .status("queued")])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		jobs.dismiss(queued)
		await jobs.cancel(queued)
		let uncertain = try #require(jobs.jobs[request])
		#expect(uncertain.state == .cancellationUncertain)
		#expect(uncertain.canDismiss && uncertain.needsObservation)
		await jobs.reconcile(uncertain)
		let stale = try #require(jobs.jobs[request])
		#expect(stale.state == .cancellationUncertain)
		#expect(stale.canDismiss && stale.needsObservation)
		#expect(!stale.canCancel)
		await jobs.cancel(stale)
		await jobs.submit(request)
		jobs.dismiss(stale)
		#expect(jobs.jobs[request] == nil)
		#expect(jobs.observationID == nil)
		#expect(jobs.refreshID == original)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7"])
		await jobs.submit(request)
		let replacement = try #require(jobs.jobs[request])
		#expect(replacement.id != queued.id && replacement.canCancel)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7", "POST command"])
	}

	@Test func repeatedQueuedReadsAfterMissingCancellationAllowDismissalWithoutReplay() async throws {
		let spy = CommandSpy([.status("queued"), .timeout, .http(404), .status("queued"), .status("queued")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		await jobs.cancel(queued)
		let vanished = try #require(jobs.jobs[request])
		#expect(vanished.state == .vanished)
		await jobs.reconcile(vanished)
		let stale = try #require(jobs.jobs[request])
		#expect(stale.state == .cancellationUncertain)
		await jobs.reconcile(stale)
		let repeated = try #require(jobs.jobs[request])
		#expect(repeated.state == .cancellationUncertain)
		#expect(repeated.canDismiss && !repeated.canCancel)
		await jobs.cancel(repeated)
		await jobs.submit(request)
		jobs.dismiss(repeated)
		#expect(jobs.jobs[request] == nil)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7", "GET 7"])
	}

	@Test func unsuccessfulCompletionDoesNotRefresh() async throws {
		let spy = CommandSpy([.status("started"), .status("completed", result: "unsuccessful")])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let running = try #require(jobs.jobs[request])
		await jobs.reconcile(running)
		#expect(jobs.jobs[request]?.state == .failed)
		#expect(jobs.refreshID == original)
	}

	@Test(arguments: [CommandSpy.Reply.timeout, .http(409)])
	private func ambiguousCancellationOnlyRetriesReads(_ reply: CommandSpy.Reply) async throws {
		let spy = CommandSpy([.status("queued"), reply, .status("queued"), .status("cancelled")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.jobs[request])
		await jobs.cancel(queued)
		let uncertain = try #require(jobs.jobs[request])
		#expect(uncertain.state == .cancellationUncertain)
		#expect(!uncertain.canCancel)
		await jobs.cancel(uncertain)
		await jobs.reconcile(uncertain)
		#expect(jobs.jobs[request]?.state == .cancelled)
		#expect(jobs.observationID == nil)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7"])
	}

	@Test(arguments: ["failed", "aborted", "orphaned"])
	func failureDoesNotPublishCompletion(_ status: String) async throws {
		let spy = CommandSpy([.status(status), .http(422)])
		let session = try await configured(spy)
		let jobs = session.commands
		let original = jobs.refreshID
		await jobs.submit(request)
		let failed = try #require(jobs.jobs[request])
		#expect(failed.state == .failed)
		#expect(jobs.refreshID == original)
		await jobs.submit(request)
		#expect(await spy.calls.count == 1)
		jobs.dismiss(failed)
		await jobs.submit(request)
		#expect(jobs.jobs[request]?.state == .rejected(.validation))
	}

	@Test func identicalIDsCannotCancelAcrossInstallationsOrAfterForget() async throws {
		let first = CommandSpy([.status("queued"), .http(200)])
		let second = CommandSpy([.status("queued")])
		let left = try await configured(first)
		let right = try await configured(second)
		await left.commands.submit(request)
		await right.commands.submit(request)
		let job = try #require(left.commands.jobs[request])
		await right.commands.cancel(job)
		await left.commands.cancel(job)
		#expect(left.commands.jobs[request]?.state == .cancelled)
		#expect(right.commands.jobs[request]?.state == .queued)
		let old = right.commands
		let stale = try #require(old.jobs[request])
		try #require(ConnectionForm.Model(session: right).forget())
		await old.cancel(stale)
		await old.submit(request)
		#expect(old.jobs.isEmpty)
		#expect(await first.calls == ["POST command", "DELETE 7"])
		#expect(await second.calls == ["POST command"])
	}
}

extension CommandJobsTests {
	@Test func queueRemovalRemainsProvisionalUntilRadarrConfirmsCancellation() async throws {
		let spy = CommandSpy([.status("queued"), .http(200), .status("queued"), .status("cancelled")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.searchJobs.first)
		await jobs.cancel(queued)
		let removed = try #require(jobs.searchJobs.first)
		#expect(removed.removedFromQueueOnly)
		#expect(removed.statusText != "Cancelled on Radarr")
		#expect(removed.statusText.localizedCaseInsensitiveContains("queue"))
		#expect(removed.statusText.localizedCaseInsensitiveContains("restart"))
		#expect(removed.canDismiss && !removed.canCancel && !removed.needsObservation)
		#expect(removed.canCheckStatus)
		await jobs.reconcile(removed)
		let stale = try #require(jobs.searchJobs.first)
		#expect(stale.removedFromQueueOnly && stale.reservesMovies)
		#expect(stale.statusText == removed.statusText)
		#expect(stale.canCheckStatus)
		await jobs.reconcile(stale)
		let confirmed = try #require(jobs.searchJobs.first)
		#expect(confirmed.statusText == "Cancelled on Radarr")
		#expect(!confirmed.removedFromQueueOnly && !confirmed.reservesMovies)
		#expect(!confirmed.canCheckStatus)
		await jobs.reconcile(confirmed)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7", "GET 7"])
	}

	@Test func manualStatusCheckRestoresRunningSearchWithoutReplayingWrites() async throws {
		let spy = CommandSpy([.status("queued"), .http(200), .status("started")])
		let session = try await configured(spy)
		let jobs = session.commands
		await jobs.submit(request)
		let queued = try #require(jobs.searchJobs.first)
		await jobs.cancel(queued)
		let removed = try #require(jobs.searchJobs.first)
		#expect(removed.removedFromQueueOnly && removed.reservesMovies)
		#expect(removed.canCheckStatus)
		#expect(removed.statusText != "Cancelled on Radarr")
		await jobs.cancel(removed)
		await jobs.submit(request)
		#expect(await spy.calls == ["POST command", "DELETE 7"])
		await jobs.reconcile(removed)
		let running = try #require(jobs.searchJobs.first)
		#expect(running.id == queued.id && running.state == .running)
		#expect(running.statusText == "Running")
		#expect(running.needsObservation && running.reservesMovies && !running.canCancel)
		#expect(running.canCheckStatus)
		#expect(await spy.calls == ["POST command", "DELETE 7", "GET 7"])
	}
}
