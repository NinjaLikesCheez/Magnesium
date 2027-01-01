import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor HistoryTransport: RadarrTransport {
	var pages: [String?]
	var status: Int
	private(set) var writes: [String] = []
	private(set) var validations = 0
	private(set) var queueReads = 0
	init(_ pages: [String?], status: Int = 200) {
		self.pages = pages
		self.status = status
	}

	private var holdNext = false
	private var held: AsyncStream<Bool>.Continuation?

	func holdNextPage() { holdNext = true }

	func releasePage() {
		let page = held
		held = nil
		page?.yield(true)
		page?.finish()
	}

	func waitForPage() async throws {
		let deadline = ContinuousClock.now + .seconds(60)
		while held == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
		try #require(held != nil)
	}

	private func pausePageIfNeeded() async throws {
		guard holdNext else { return }
		holdNext = false
		// Each response needs its own release signal, including the immediate page-one rebase.
		let (stream, page) = AsyncStream<Bool>.makeStream()
		held = page
		let watchdog = Task {
			try await Task.sleep(for: .seconds(60))
			page.finish()
		}
		defer { watchdog.cancel() }
		var iterator = stream.makeAsyncIterator()
		let released = await iterator.next()
		try Task.checkCancellation()
		try #require(released == true)
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let body: String
		var code = 200
		switch url.lastPathComponent {
		case "status": return try await Probe().send(request)
		case "history":
			#expect(request.httpMethod == "GET")
			if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
				query.contains(URLQueryItem(name: "downloadId", value: "A")) {
				#expect(query.contains(URLQueryItem(name: "movieIds", value: "7")))
				#expect(query.contains(URLQueryItem(name: "page", value: "1")))
				validations += 1
			}
			guard !pages.isEmpty, let page = pages.removeFirst() else { throw URLError(.timedOut) }
			try await pausePageIfNeeded()
			body = page
		case "queue":
			#expect(request.httpMethod == "GET")
			queueReads += 1
			body = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		default:
			#expect(request.httpMethod == "POST")
			writes.append(url.lastPathComponent)
			if status == 0 { throw URLError(.timedOut) }
			code = status
			body = "{}"
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@MainActor @Suite struct HistoryTests {
	private let grab = #"{"id":9,"movieId":7,"movie":{"id":7,"title":"Dawn"},"downloadId":"A","eventType":"grabbed"}"#
	private let failed = #"{"id":10,"movieId":7,"downloadId":"A","eventType":"downloadFailed"}"#
	private let orphan = #"{"id":8,"sourceTitle":"Harbor","eventType":"future"}"#

	private func page(_ records: [String], number: Int = 1, total: Int = 3) -> String {
		let rows = records.joined(separator: ",")
		return "{\"page\":\(number),\"pageSize\":2,\"totalRecords\":\(total),\"records\":[\(rows)]}"
	}

	private func model(_ transport: HistoryTransport) async throws -> MovieHistory.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return MovieHistory.Model(session: session, pageSize: 2)
	}

	@Test func shiftedPagesRestartAtNewestAndPreserveOrphans() async throws {
		let transport = HistoryTransport([
			page([grab, orphan]), nil, page([orphan, #"{"id":6}"#], number: 2, total: 4),
			page([failed, grab], total: 4), page([orphan], number: 2, total: 4),
		])
		let history = try await model(transport)
		await history.load()
		#expect(history.items?.last?.heading == "Harbor")
		#expect(history.items?.last?.label == "Other activity")
		#expect(history.canMark(9))
		#expect(!history.canMark(8))
		await history.load(page: 2)
		#expect(history.failedPage == 2)
		#expect(history.items?.map(\.id) == [9, 8])
		#expect(!history.canMark(9))
		await history.load(page: 2)
		#expect(history.items?.map(\.id) == [10, 9])
		#expect(history.related(to: 9).map(\.id) == [10])
		#expect(!history.canMark(9))
		await history.load(page: 2)
		#expect(history.items?.map(\.id) == [10, 9, 8])
		#expect(history.nextPage == nil)
	}

	@Test(arguments: [true, false]) func externalFailureBlocksStaleConfirmation(fromMovie: Bool) async throws {
		let latest = page([failed, grab], total: 2)
		let transport = HistoryTransport([page([grab]), latest, latest, latest])
		let activity = try await model(transport)
		let movie = MovieHistory.Model(session: activity.session, movieID: 7, pageSize: 2)
		let stale = fromMovie ? movie : activity
		let fresh = fromMovie ? activity : movie
		await stale.load()
		stale.selected = 9
		let event = try #require(stale.snapshot)
		await fresh.load()
		#expect(!fresh.canMark(9))
		await stale.markFailed(event)
		#expect(await transport.validations == 1)
		#expect(await transport.writes.isEmpty)
		#expect(stale.outcome(9) == nil)
		#expect(stale.related(to: 9).map(\.id) == [10])
		#expect(!stale.canMark(9))
	}

	@Test(arguments: [true, false], [true, false])
	func siblingRefreshDuringCredentials(fromMovie: Bool, sameDownload: Bool) async throws {
		let initial = page([grab], total: 1)
		let unrelated = #"{"id":11,"movieId":7,"downloadId":"B","eventType":"downloadFailed"}"#
		let latest = page([sameDownload ? failed : unrelated, grab], total: 2)
		let transport = HistoryTransport([initial, initial, latest, latest])
		let global = try await model(transport)
		let movie = MovieHistory.Model(session: global.session, movieID: 7, pageSize: 2)
		let writer = fromMovie ? movie : global
		let sibling = fromMovie ? global : movie
		await writer.load()
		let event = try #require(writer.items?.first)
		try #require(writer.canMark(9))
		writer.session.mutationCredentialWait = { @MainActor in
			writer.session.mutationCredentialWait = nil
			#expect(await transport.validations == 1)
			#expect(await transport.writes.isEmpty)
			#expect(sibling.outcome(9) == .sending)
			await sibling.load()
			#expect(sibling.items?.map(\.id) == [sameDownload ? 10 : 11, 9])
			#expect(writer.items?.map(\.id) == [9])
		}
		defer { writer.session.mutationCredentialWait = nil }
		await writer.markFailed(event)
		#expect(writer.session.mutationCredentialWait == nil)
		#expect(await transport.validations == 1)
		if sameDownload {
			#expect(await transport.writes.isEmpty)
			#expect(writer.outcome(9) == nil)
			#expect(!writer.canMark(9))
		} else {
			#expect(await transport.writes == ["9"])
			#expect(writer.outcome(9) == .accepted)
		}
	}

	@Test(arguments: [true, false])
	func delayedPredecessorDuringCredentials(fromMovie: Bool) async throws {
		let (writer, transport) = try await deliverPredecessor(fromMovie: fromMovie, status: 200)
		#expect(await transport.writes == ["9"])
		#expect(writer.outcome(9) == .accepted)
	}

	@Test(arguments: [true, false])
	func delayedPredecessorRecovery(fromMovie: Bool) async throws {
		let (writer, transport) = try await deliverPredecessor(fromMovie: fromMovie, status: 403)
		let sent = await transport.writes
		#expect(sent.isEmpty || sent == ["9"])
		if !sent.isEmpty { #expect(writer.problem == .key) }
		#expect(writer.outcome(9) == nil)
		await writer.load()
		try #require(!writer.stale)
		try #require(writer.items?.map(\.id) == [9, 8])
		#expect(await transport.writes == sent)
		try #require(writer.canMark(9))
		let event = try #require(writer.items?.first)
		await writer.markFailed(event)
		#expect(await transport.validations == 2)
		#expect(await transport.writes == sent + ["9"])
		#expect(writer.problem == .key)
		#expect(writer.canMark(9))
	}

	private func deliverPredecessor(fromMovie: Bool, status: Int) async throws -> (MovieHistory.Model, HistoryTransport) {
		let older = #"{"id":8,"movieId":7,"downloadId":"A","eventType":"downloadFailed"}"#
		let current = page([grab, older], total: 2)
		let transport = HistoryTransport([page([older], total: 1), current, current, current, current], status: status)
		let global = try await model(transport)
		let movie = MovieHistory.Model(session: global.session, movieID: 7, pageSize: 2)
		let writer = fromMovie ? movie : global
		let sibling = fromMovie ? global : movie
		await transport.holdNextPage()
		let pending = Task { await sibling.load() }
		defer { pending.cancel(); writer.session.mutationCredentialWait = nil }
		try await transport.waitForPage()
		await writer.load()
		try #require(writer.items?.map(\.id) == [9, 8])
		let event = try #require(writer.items?.first)
		try #require(writer.canMark(9))
		writer.session.mutationCredentialWait = { @MainActor in
			writer.session.mutationCredentialWait = nil
			#expect(await transport.validations == 1)
			#expect(await transport.writes.isEmpty)
			#expect(sibling.outcome(9) == .sending)
			#expect(sibling.loading)
			await transport.releasePage()
			await pending.value
			#expect(sibling.items?.map(\.id) == [8])
			#expect(writer.items?.map(\.id) == [9, 8])
			#expect(await transport.writes.isEmpty)
		}
		await writer.markFailed(event)
		try #require(writer.session.mutationCredentialWait == nil)
		#expect(await transport.validations == 1)
		return (writer, transport)
	}

	@Test(arguments: [true, false])
	func delayedPageWithoutGrabRequiresFreshValidation(fromMovie: Bool) async throws {
		let initial = page([grab], total: 1)
		let other = #"{"id":11,"movieId":7,"downloadId":"B","eventType":"downloadFailed"}"#
		let delayed = page([other, failed], total: 3)
		let latest = page([failed, grab], total: 2)
		let transport = HistoryTransport([delayed, initial, initial, latest, latest, latest])
		let global = try await model(transport)
		let movie = MovieHistory.Model(session: global.session, movieID: 7, pageSize: 2)
		let writer = fromMovie ? movie : global
		let sibling = fromMovie ? global : movie
		await transport.holdNextPage()
		let pending = Task { await sibling.load() }
		defer { pending.cancel(); writer.session.mutationCredentialWait = nil }
		try await transport.waitForPage()
		await writer.load()
		let event = try #require(writer.items?.first)
		try #require(writer.canMark(9))
		writer.session.mutationCredentialWait = { @MainActor in
			writer.session.mutationCredentialWait = nil
			#expect(await transport.validations == 1)
			#expect(sibling.outcome(9) == .sending)
			await transport.releasePage()
			await pending.value
			#expect(sibling.items?.map(\.id) == [11, 10])
			#expect(writer.items?.map(\.id) == [9])
			#expect(await transport.writes.isEmpty)
		}
		await writer.markFailed(event)
		#expect(writer.session.mutationCredentialWait == nil)
		#expect(await transport.writes.isEmpty)
		#expect(writer.outcome(9) == nil)
		#expect(!writer.canMark(9))
		await writer.load()
		#expect(!writer.canMark(9))
		#expect(await transport.writes.isEmpty)
	}

	@Test(arguments: [true, false])
	func shiftedSiblingPageRevokesBeforeRebase(fromMovie: Bool) async throws {
		let initial = page([grab], total: 1)
		let first = page([#"{"id":13,"movieId":7}"#, #"{"id":12,"movieId":7}"#], total: 3)
		let shifted = page([failed, #"{"id":6,"movieId":7}"#], number: 2, total: 5)
		let latest = page([failed, grab], total: 2)
		let transport = HistoryTransport([first, shifted, initial, initial, latest, latest, latest])
		let global = try await model(transport)
		let movie = MovieHistory.Model(session: global.session, movieID: 7, pageSize: 2)
		let writer = fromMovie ? movie : global
		let sibling = fromMovie ? global : movie
		await sibling.load()
		try #require(sibling.nextPage == 2)
		await transport.holdNextPage()
		let pending = Task { await sibling.load(page: 2) }
		defer { pending.cancel(); writer.session.mutationCredentialWait = nil }
		try await transport.waitForPage()
		await writer.load()
		let event = try #require(writer.items?.first)
		try #require(writer.canMark(9))
		writer.session.mutationCredentialWait = { @MainActor in
			writer.session.mutationCredentialWait = nil
			#expect(await transport.validations == 1)
			#expect(sibling.outcome(9) == .sending)
			await transport.holdNextPage()
			await transport.releasePage()
			do { try await transport.waitForPage() } catch { Issue.record(error) }
			#expect(sibling.loading)
			#expect(sibling.items?.map(\.id) == [13, 12])
		}
		await writer.markFailed(event)
		#expect(writer.session.mutationCredentialWait == nil)
		#expect(await transport.writes.isEmpty)
		#expect(writer.outcome(9) == nil)
		await transport.releasePage()
		await pending.value
		await writer.load()
		#expect(writer.related(to: 9).map(\.id) == [10])
		#expect(!writer.canMark(9))
		#expect(await transport.writes.isEmpty)
	}

	@Test func newerFailureDuringMarkFailedCredentialsPreventsPost() async throws {
		let initial = page([grab], total: 1)
		let latest = page([failed, grab], total: 2)
		// Leave a fourth response for reconciliation if the stale POST escapes.
		let transport = HistoryTransport([initial, initial, latest, latest])
		let history = try await model(transport)
		await history.load()
		let event = try #require(history.items?.first)
		try #require(history.canMark(9))
		history.session.mutationCredentialWait = { @MainActor in
			history.session.mutationCredentialWait = nil
			#expect(await transport.validations == 1)
			#expect(await transport.writes.isEmpty)
			#expect(history.outcome(9) == .sending)
			#expect(history.items?.map(\.id) == [9])
			await history.load()
			#expect(!history.stale)
			#expect(history.items?.map(\.id) == [10, 9])
			#expect(history.related(to: 9).map(\.id) == [10])
		}
		defer { history.session.mutationCredentialWait = nil }
		await history.markFailed(event)
		#expect(history.session.mutationCredentialWait == nil)
		#expect(await transport.validations == 1)
		#expect(await transport.writes.isEmpty)
		#expect(history.outcome(9) == nil)
		#expect(!history.canMark(9))
	}

	@Test func failedValidationNeverSubmitsOnRefresh() async throws {
		let transport = HistoryTransport([page([grab]), nil, page([grab])])
		let history = try await model(transport)
		await history.load()
		let event = try #require(history.items?.first)
		await history.markFailed(event)
		#expect(history.problem == .offline)
		#expect(history.outcome(9) == nil)
		await history.load()
		#expect(history.canMark(9))
		#expect(await transport.writes.isEmpty)
	}

	@Test(arguments: [200, 0, 403]) func markingReconcilesWithoutReplay(status: Int) async throws {
		let transport = HistoryTransport([page([grab]), page([grab]), page([grab]), page([failed, grab])], status: status)
		let history = try await model(transport)
		let queue = MovieQueue.Model(session: history.session)
		await queue.load()
		await history.load()
		let event = try #require(history.items?.first)
		await history.markFailed(event)
		#expect(await transport.writes == ["9"])
		if status == 403 {
			#expect(history.problem == .key)
			#expect(history.canMark(9))
			#expect(history.outcome(9) == nil)
			return
		}
		#expect(await transport.queueReads == 2)
		#expect(history.outcome(9) == (status == 0 ? .uncertain : .accepted))
		#expect(!history.canMark(9))
		let other = MovieHistory.Model(session: history.session, movieID: 7, pageSize: 2)
		await other.load()
		#expect(other.outcome(9) == history.outcome(9))
		#expect(other.related(to: 9).map(\.id) == [10])
		await other.markFailed(event)
		await history.markFailed(event)
		#expect(await transport.writes == ["9"])
	}

	@Test func selectedDetailTracksOrphanAndRetainsLastKnownEventUntilListedAgain() async throws {
		let unlinked = #"{"id":9,"movieId":7,"downloadId":"A","eventType":"grabbed","sourceTitle":"Harbor"}"#
		let transport = HistoryTransport([
			page([grab]), page([unlinked]), page([failed, orphan]), page([grab], number: 2),
		])
		let history = try await model(transport)
		await history.load()
		history.selected = 9
		#expect(history.snapshot?.matchedMovie?.id == 7)
		await history.load()
		#expect(history.snapshot?.matchedMovie == nil)
		#expect(history.snapshot?.heading == "Harbor")
		#expect(history.snapshotIsListed)
		#expect(!history.canMark(9))
		await history.load()
		#expect(history.selected == 9)
		#expect(history.snapshot?.heading == "Harbor")
		#expect(!history.snapshotIsListed)
		#expect(!history.canMark(9))
		await history.load(page: 2)
		#expect(history.snapshotIsListed)
		#expect(history.snapshot?.matchedMovie?.id == 7)
		#expect(!history.canMark(9))
	}

	@Test func failedReconciliationKeepsSelectionAndRetryIsReadOnly() async throws {
		let transport = HistoryTransport([page([grab]), page([grab]), nil, page([failed])], status: 0)
		let history = try await model(transport)
		await history.load()
		history.selected = 9
		let event = try #require(history.snapshot)
		await history.markFailed(event)
		#expect(history.stale)
		#expect(history.failedPage == 1)
		#expect(history.problem == .offline)
		#expect(history.outcome(9) == .uncertain)
		await history.load()
		#expect(history.selected == 9)
		#expect(history.snapshot?.id == 9)
		#expect(history.related(to: 9).map(\.id) == [10])
		#expect(!history.stale)
		#expect(await transport.writes == ["9"])
	}

	@Test func cannotConfirmAfterConnectionReplacementOrAgainstAnOrphan() async throws {
		let missing = #"{"id":11,"movieId":7,"eventType":"grabbed"}"#
		let transport = HistoryTransport([page([grab, missing])])
		let history = try await model(transport)
		await history.load()
		let events = try #require(history.items)
		await history.markFailed(events[1])
		history.session.invalidateForRemoval(removed: true)
		await history.markFailed(events[0])
		#expect(await transport.writes.isEmpty)
	}

	@Test func distinctEventsNeverCollapseByDownloadID() async throws {
		let other = #"{"id":12,"movieId":4,"downloadId":"A","eventType":"downloadFailed"}"#
		let upgrade = #"{"id":6,"movieId":7,"eventType":"movieFileDeleted","data":{"Reason":"Upgrade"}}"#
		let history = try await model(HistoryTransport([page([other, grab]), page([upgrade], number: 2)]))
		await history.load()
		await history.load(page: 2)
		#expect(history.items?.map(\.id) == [12, 9, 6])
		#expect(history.related(to: 9).isEmpty)
		#expect(history.canMark(9))
		#expect(history.items?.last?.label == "File deleted for upgrade")
	}
}
