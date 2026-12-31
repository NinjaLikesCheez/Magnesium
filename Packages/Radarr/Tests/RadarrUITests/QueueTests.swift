import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor QueueTransport: RadarrTransport {
	var pages: [String?]
	private(set) var requests: [String] = []
	private(set) var writes: [URLRequest] = []
	let writeStatus: Int
	private var pause: AsyncStream<CheckedContinuation<Void, Never>>.Continuation?
	init(_ pages: [String?], writeStatus: Int = 200) {
		self.pages = pages
		self.writeStatus = writeStatus
	}

	func suspendNextResponse() -> AsyncStream<CheckedContinuation<Void, Never>> {
		let (stream, continuation) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		pause = continuation
		return stream
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if request.httpMethod == "GET" {
			#expect(url.lastPathComponent == "queue")
		} else {
			writes.append(request)
		}
		requests.append(url.query ?? "")
		guard !pages.isEmpty, let body = pages.removeFirst() else { throw URLError(.notConnectedToInternet) }
		if let pause {
			self.pause = nil
			await withCheckedContinuation { continuation in
				pause.yield(continuation)
				pause.finish()
			}
		}
		let status = request.httpMethod == "GET" ? 200 : writeStatus
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite struct QueueTests {
	@Test func progressRequiresATransferAndKnownTotal() throws {
		let raw = """
			[{"id":1,"status":"downloading","size":100,"sizeleft":100},
			 {"id":2,"status":"downloading","sizeleft":0},
			 {"id":3,"status":"downloading","size":0,"sizeleft":0},
			 {"id":4,"status":"delay","timeleft":"00:12:00","size":100,"sizeleft":0},
			 {"id":5,"status":"downloading","size":100,"sizeleft":25,"estimatedCompletionTime":"2026-02-01T10:00:00Z"},
			 {"id":6,"status":"completed","trackedDownloadState":"importBlocked","size":100,"sizeleft":0},
			 {"id":7,"trackedDownloadStatus":"warning","statusMessages":[{"title":"Check","messages":["Match"]}]}]
			"""
		let rows = try JSONDecoder().decode([QueueItem].self, from: Data(raw.utf8))
		#expect(rows.map(\.progress) == [0, nil, nil, nil, 0.75, nil, nil])
		#expect(rows[3].stateLabel == "Delayed")
		#expect(rows[3].eta == "00:12:00")
		#expect(rows[4].eta != nil)
		#expect(rows[5].stateLabel == "Import blocked")
		#expect(rows.filter(\.needsAttention).map(\.id) == [6, 7])
		#expect(rows[6].messages == ["Check", "Match"])
	}

	@MainActor private func model(_ transport: any RadarrTransport) async throws -> MovieQueue.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return MovieQueue.Model(session: session, pageSize: 2)
	}

	@Test @MainActor func liveSyncKeepsInspectedPageAndDefersDuringReview() async throws {
		let transport = QueueTransport([
			#"{"page":1,"pageSize":2,"totalRecords":4,"records":[{"id":1},{"id":2}]}"#,
			#"{"page":2,"pageSize":2,"totalRecords":4,"records":[{"id":3},{"id":4}]}"#,
			#"{"page":1,"pageSize":4,"totalRecords":4,"records":[{"id":1},{"id":2},{"id":3,"title":"New"},{"id":4}]}"#,
		])
		let queue = try await model(transport)
		await queue.load()
		await queue.load(page: 2)
		queue.selected = 3
		queue.reviewing = true
		await queue.refreshVisible()
		#expect(await transport.requests.count == 2)
		queue.reviewing = false
		await queue.refreshVisible()
		#expect(queue.items?.map(\.id) == [1, 2, 3, 4])
		#expect(queue.selectedItem?.title == "New")
		#expect(queue.nextPage == 3)
		#expect(await transport.writes.isEmpty)
	}

	@Test @MainActor func pagesByQueueIDDespiteStaleTotalsAndRetriesTheFailedPage() async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":0,"records":[{"id":1,"movieId":7},{"id":2,"movieId":7}]}"#
		let last = #"{"page":2,"pageSize":2,"totalRecords":99,"records":[{"id":3,"title":"Unknown"}]}"#
		let transport = QueueTransport([first, nil, last, nil, #"{"page":1,"pageSize":2,"totalRecords":99,"records":[]}"#])
		let queue = try await model(transport)
		await queue.load()
		#expect(queue.items?.map(\.matchedID) == [7, 7])
		#expect(queue.nextPage == 2)
		queue.selected = 2
		await queue.load(page: 2)
		#expect(queue.problem == .offline)
		#expect(queue.failedPage == 2)
		#expect(queue.selected == 2)
		await queue.load(page: 2)
		#expect(queue.items?.map(\.id) == [1, 2, 3])
		#expect(queue.items?.last?.matchedID == nil)
		#expect(queue.items?.last?.heading == "Unknown")
		#expect(queue.nextPage == nil)
		#expect(queue.problem == nil)
		await queue.load()
		#expect(queue.items?.count == 3)
		#expect(queue.failedPage == 1)
		await queue.load()
		#expect(queue.items?.isEmpty == true)
		#expect(queue.nextPage == nil)
		let requests = await transport.requests
		#expect(requests.map { $0.contains("page=2&") } == [false, true, true, false, false])
	}

	@Test func eligibilityUsesPendingStatusAndClientCapability() throws {
		let raw = """
			[{"id":1,"movieId":7,"status":"delay"},
			 {"id":2,"movieId":7,"status":"downloadClientUnavailable"},
			 {"id":3,"movieId":7,"status":"paused","downloadId":"a","downloadClientHasPostImportCategory":true},
			 {"id":4,"status":"completed","downloadId":"b"},
			 {"id":5,"status":"future"},{"id":0,"status":"delay","movieId":7},
			 {"id":6,"status":"delay","movieId":7,"downloadId":"c"}]
			"""
		let rows = try JSONDecoder().decode([QueueItem].self, from: Data(raw.utf8))
		func eligible(_ action: QueueAction) -> [Int] { rows.filter { $0.supports(action) }.map(\.id) }
		#expect(eligible(.grab) == [1, 2])
		#expect(eligible(.remove(.init())) == [1, 2, 3])
		#expect(eligible(.remove(.init(client: .delete))) == [3, 4])
		#expect(eligible(.remove(.init(client: .category))) == [3])
		#expect(eligible(.remove(.init(block: .block))) == [1, 2, 3])
		#expect(eligible(.remove(.init(block: .replace))) == [3])
	}

	private let pending = #"{"id":1,"status":"delay","movieId":7,"title":"Harbor"}"#
	private let other = #"{"id":2,"status":"delay","movieId":9,"title":"North"}"#
	private let active = #"{"id":3,"status":"paused","downloadId":"sample","movieId":7}"#

	private func page(_ entries: String...) -> String {
		let records = entries.joined(separator: ",")
		return #"{"page":1,"pageSize":2,"totalRecords":\#(entries.count),"records":[\#(records)]}"#
	}

	@Test @MainActor func blockWithoutReplacementDisclosesFailureOnlyForTrackedTargets() async throws {
		let queue = try await model(QueueTransport([page(pending, active)]))
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let action = QueueAction.remove(.init(block: .block))
		let mixed = review.preview(action, selection: [1, 3]).consequences
		#expect(mixed.contains("marks tracked downloads as failed"))
		#expect(mixed.contains("without requesting replacements"))
		#expect(!mixed.contains("ignored"))
		#expect(!review.preview(action, selection: [1]).consequences.contains("failed"))
	}

	private let related = #"{"id":4,"status":"downloadClientUnavailable","movieId":7,"title":"Harbor HD"}"#

	@Test @MainActor func resyncDuringCredentialPreventsBulkDeletion() async throws {
		let start = page(pending, other)
		let transport = QueueTransport([start, start])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		try await revokeDuringCredential(queue.session, event: .connected) {
			await review.confirm(.remove(.init(block: .block)), selection: [1, 2])
		}
		#expect(await transport.writes.isEmpty)
		#expect(await transport.requests.count == 2)
		#expect(review.reply == .none)
		#expect(review.results == [1: .notSent, 2: .notSent])
	}

	@Test @MainActor func removalRevealsHiddenPendingReleaseWithoutAttributingAnOutcomeToIt() async throws {
		// Radarr returns only the best pending release per movie, even during preflight.
		let start = page(pending)
		let transport = QueueTransport([start, start, "", page(related)])
		let queue = try await model(transport)
		await queue.load()
		queue.selected = 1
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let action = QueueAction.remove(.init())
		let preview = review.preview(action, selection: [1])
		#expect(preview.collateral.isEmpty)
		#expect(preview.consequences.contains("may also clear unselected pending releases"))
		#expect(preview.consequences.contains("even those not shown"))

		await review.confirm(action, selection: [1])

		#expect(await transport.writes.map { $0.url?.lastPathComponent } == ["1"])
		#expect(queue.items?.map(\.id) == [4])
		#expect(queue.selectedItem == nil)
		#expect(review.collateral.isEmpty)
		#expect(review.results == [1: .absent])
		#expect(review.results[1]?.rawValue == "No longer shown in the queue")
	}

	@Test(arguments: [QueueAction.grab, .remove(.init(block: .block))]) @MainActor
	func individualReviewTracksUnselectedPendingReleasesWithoutSubmittingThem(action: QueueAction) async throws {
		let start = page(pending, related)
		let transport = QueueTransport([start, start, "", nil, page(), page(related)])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: [try #require(queue.items?.first)])
		let preview = review.preview(action, selection: [1])
		#expect(preview.targets.map(\.id) == [1])
		#expect(preview.collateral.map(\.id) == [4])
		#expect(preview.consequences.contains("unselected"))
		await review.confirm(action, selection: [1])
		#expect(review.collateral.map(\.id) == [4])
		#expect(review.results == [1: .unknown, 4: .unknown])
		await review.recheck()
		#expect(review.results == [1: .absent, 4: .absent])
		await review.recheck()
		#expect(review.results == [1: .absent, 4: .present])
		#expect(await transport.writes.map { $0.url?.lastPathComponent } == ["1"])
	}

	@Test @MainActor func bulkRemovalObservesOnlyRelatedPendingRowsOutsideTheRequest() async throws {
		let first = page(pending, active).replacingOccurrences(of: "\"totalRecords\":2", with: "\"totalRecords\":4")
		let last = page(related, other).replacingOccurrences(of: "\"page\":1", with: "\"page\":2")
		let full = page(pending, active, related, other).replacingOccurrences(of: "\"pageSize\":2", with: "\"pageSize\":4")
		let after = page(active, other).replacingOccurrences(of: "\"pageSize\":2", with: "\"pageSize\":4")
		let transport = QueueTransport([first, last, full, "{}", after])
		let queue = try await model(transport)
		await queue.load()
		await queue.load(page: 2)
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let action = QueueAction.remove(.init())
		#expect(review.preview(action, selection: [1]).collateral.map(\.id) == [4])
		#expect(review.preview(action, selection: [1, 4]).collateral.isEmpty)
		#expect(review.preview(action, selection: [3]).collateral.isEmpty)
		await review.confirm(action, selection: [1, 3])
		#expect(review.results == [1: .absent, 3: .present, 4: .absent])
		let writes = await transport.writes
		#expect(writes.count == 1)
		let body = try #require(writes.first?.httpBody)
		#expect(try JSONDecoder().decode([String: [Int]].self, from: body) == ["ids": [1, 3]])
	}

	@Test @MainActor func preflightFindsNewCollateralAndDetectsReusedIDs() async throws {
		let changed = related.replacingOccurrences(of: "Harbor HD", with: "West")
		let transport = QueueTransport([page(pending, other), page(pending, related), "", page(changed)])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let action = QueueAction.remove(.init())
		#expect(review.preview(action, selection: [1]).collateral.isEmpty)
		await review.confirm(action, selection: [1])
		#expect(review.results == [1: .absent, 4: .changed])
		#expect(await transport.writes.count == 1)
	}

	@Test @MainActor func cancellationAndReusedIDsNeverWrite() async throws {
		let transport = QueueTransport([page(pending), page(pending.replacingOccurrences(of: "Harbor", with: "West"))])
		let queue = try await model(transport)
		await queue.load()
		let rows = try #require(queue.items)
		let cancelled = QueueReview(queue: queue, rows: rows)
		cancelled.cancel()
		await cancelled.confirm(.grab, selection: [1])
		#expect(await transport.requests.count == 1)
		let review = QueueReview(queue: queue, rows: rows)
		await review.confirm(.grab, selection: [1])
		#expect(review.results == [1: .stale])
		#expect(await transport.writes.isEmpty)
	}

	@Test @MainActor func mixedSelectionAndLostReplyRecheckWithoutReplay() async throws {
		let start = page(pending, active)
		let transport = QueueTransport([start, start, nil, nil, page(active)])
		let queue = try await model(transport)
		await queue.load()
		queue.selected = 1
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let original = queue.session.activityRevision
		await review.confirm(.grab, selection: [1, 3])
		#expect(queue.session.activityRevision != original)
		#expect(queue.activityItems == nil)
		#expect(await transport.requests.count == 4)
		#expect(review.results == [1: .unknown, 3: .ineligible])
		#expect(review.reply == .uncertain)
		#expect(review.problem != nil)
		#expect(queue.failedPage == 1)
		await review.confirm(.grab, selection: [1])
		await review.recheck()
		#expect(review.results == [1: .absent, 3: .ineligible])
		#expect(review.reply == .uncertain)
		#expect(queue.selected == 1 && queue.selectedItem == nil)
		#expect(queue.failedPage == nil)
		#expect(await transport.writes.map { $0.url?.lastPathComponent } == ["1"])
	}

	@Test(arguments: [200, 404, 405]) @MainActor
	func blocklistInvalidationSurvivesFailedReadback(status: Int) async throws {
		let start = page(active)
		let transport = QueueTransport([start, start, "", nil], writeStatus: status)
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let history = queue.session.historyChanges.revision
		let blocklist = queue.session.blocklistChanges.revision
		await review.confirm(.remove(.init(block: .block)), selection: [3])
		#expect((history != queue.session.historyChanges.revision) == (status == 200))
		#expect((blocklist != queue.session.blocklistChanges.revision) == (status == 200))
		#expect(await transport.writes.count == 1)
	}

	@Test(arguments: [QueueAction.grab, .remove(.init(block: .block))]) @MainActor
	func uncertainWriteInvalidatesAffectedListsOnlyOnce(action: QueueAction) async throws {
		let start = page(pending)
		let queue = try await model(QueueTransport([start, start, nil, nil, page()]))
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let history = queue.session.historyChanges.revision
		let blocklist = queue.session.blocklistChanges.revision
		await review.confirm(action, selection: [1])
		#expect(review.reply == .uncertain)
		#expect(history != queue.session.historyChanges.revision)
		if case .grab = action {
			#expect(blocklist == queue.session.blocklistChanges.revision)
		} else {
			#expect(blocklist != queue.session.blocklistChanges.revision)
		}
		let revised = queue.session.historyChanges.revision
		await review.recheck()
		#expect(revised == queue.session.historyChanges.revision)
	}

	@Test @MainActor func bulkSuccessDoesNotAssumeEveryEntryDisappeared() async throws {
		let start = page(pending, other)
		let transport = QueueTransport([start, start, "{}", page(other)])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.remove(.init()), selection: [1, 2])
		#expect(review.reply == .accepted)
		#expect(review.results == [1: .absent, 2: .present])
		#expect(queue.items?.map(\.id) == [2])
		#expect(await transport.writes.map { $0.url?.lastPathComponent } == ["bulk"])
	}

	@Test @MainActor func bulkGrabCanPartiallySucceedBefore404() async throws {
		let start = page(pending, other)
		let transport = QueueTransport([start, start, "", page(other)], writeStatus: 404)
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.grab, selection: [1, 2])
		#expect(review.reply == .uncertain)
		#expect(review.results == [1: .absent, 2: .present])
		#expect(await transport.writes.count == 1)
	}

	@Test @MainActor func ambiguousTrackedDownloadOrQueueIDStopsClientDeletion() async throws {
		for collision in [active, active.replacingOccurrences(of: "\"id\":3", with: "\"id\":4")] {
			let transport = QueueTransport([page(active), page(active, collision)])
			let queue = try await model(transport)
			await queue.load()
			let review = QueueReview(queue: queue, rows: try #require(queue.items))
			await review.confirm(.remove(.init(client: .delete)), selection: [3])
			#expect(await transport.writes.isEmpty)
			#expect(review.reply == .none)
		}
	}

	@Test @MainActor func invalidatedRecheckCannotReportAnOldQueueOutcome() async throws {
		let start = page(pending)
		let transport = QueueTransport([start, start, "", start, start, page()])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.remove(.init()), selection: [1])
		try #require(review.results == [1: .present])

		var pendingRead = await transport.suspendNextResponse().makeAsyncIterator()
		let recheck = Task { await review.recheck() }
		let response = try #require(await pendingRead.next())
		await queue.load()
		await queue.load()
		#expect(await transport.requests.count == 5)
		response.resume()
		await recheck.value

		#expect(review.results == [1: .unknown])
		#expect(queue.items?.isEmpty == true)
		#expect(queue.failedPage == nil)
		#expect(await transport.requests.count == 6)
		#expect(await transport.writes.count == 1)
	}

	@Test(arguments: [false, true]) @MainActor
	func replacingConnectionDuringBulkRemoval(afterDispatch: Bool) async throws {
		let start = page(pending, other)
		let spy = ImportSpy([(200, start), (200, start), (200, "{}")])
		let queue = try await model(spy)
		let session = queue.session
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://replacement.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		let tick = ManualTick()
		if afterDispatch {
			await spy.suspendNext("DELETE bulk", tick: tick)
		} else {
			session.mutationCredentialWait = { await tick.wait() }
		}
		let action = QueueAction.remove(.init(block: .block))
		let task = Task {
			defer { tick.ticks.continuation.finish() }
			await review.confirm(action, selection: [1, 2])
		}
		let gate = try await tick.next()
		session.mutationCredentialWait = nil
		#expect(editor.save())
		let history = session.historyChanges.revision
		let blocklist = session.blocklistChanges.revision
		gate.resume()
		await task.value
		await review.recheck()
		await review.confirm(action, selection: [1, 2])
		#expect(review.reply == (afterDispatch ? .uncertain : .none))
		let outcome: QueueReview.Result = afterDispatch ? .unknown : .notSent
		#expect(review.results == [1: outcome, 2: outcome])
		#expect(session.historyChanges.revision == history)
		#expect(session.blocklistChanges.revision == blocklist)
		let expected = ["GET queue", "GET queue"] + (afterDispatch ? ["DELETE bulk"] : [])
		#expect(await spy.calls == expected)
	}

	@Test @MainActor func replacingInstallationDuringPreflightPreventsDispatch() async throws {
		let transport = QueueTransport([page(pending), page(pending)])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		var pendingRead = await transport.suspendNextResponse().makeAsyncIterator()
		let submission = Task { await review.confirm(.grab, selection: [1]) }
		let response = try #require(await pendingRead.next())
		queue.session.invalidateForRemoval(removed: true)
		response.resume()
		await submission.value
		#expect(await transport.writes.isEmpty)
	}

	@Test @MainActor func filtersLeaveMissingAndConflictingMatchesInspectable() throws {
		let raw = """
			[{"id":7,"movieId":5,"movie":{"id":4},"title":"Wind"},
			 {"id":8,"movieId":0,"title":"Harbor"}, {"id":9,"movie":{"id":3,"title":"Sky"}}]
			"""
		let rows = try JSONDecoder().decode([QueueItem].self, from: Data(raw.utf8))
		#expect(rows.map(\.matchedID) == [nil, nil, 3])
		let options = MovieQueue.Options(filter: .unmatched, byTitle: true)
		#expect(options.visible(rows).map(\.heading) == ["Harbor", "Wind"])
	}

	@Test @MainActor func fullRewindRecoversTheShortTailWithoutRevisitingTheProbe() async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":4,"records":[{"id":1},{"id":2}]}"#
		let second = #"{"page":2,"pageSize":2,"totalRecords":4,"records":[{"id":3},{"id":4}]}"#
		let rewind = #"{"page":1,"pageSize":2,"totalRecords":3,"records":[{"id":2},{"id":3}]}"#
		let tail = #"{"page":2,"pageSize":2,"totalRecords":3,"records":[{"id":4}]}"#
		for continuation in [tail, second, rewind] {
			let transport = QueueTransport([first, second, rewind, continuation])
			let queue = try await model(transport)
			await queue.load()
			await queue.load(page: 2)
			try #require(queue.nextPage == 3)
			var pending = await transport.suspendNextResponse().makeAsyncIterator()
			let probe = Task { await queue.load(page: 3) }
			let response = try #require(await pending.next())
			#expect(queue.items?.map(\.id) == [1, 2, 3, 4])
			response.resume()
			await probe.value
			let requests = await transport.requests
			#expect(requests.last?.contains("page=2&") == true)
			let expected = continuation == rewind ? [2, 3] : [2, 3, 4]
			#expect(queue.items?.map(\.id) == expected)
			#expect(queue.nextPage == nil)
			#expect(await transport.requests.count == 4)
		}
	}

	@Test @MainActor func selectionMadeDuringRefreshSurvivesUntilItsPageReturns() async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":3,"records":[{"id":1},{"id":2}]}"#
		let last = #"{"page":2,"pageSize":2,"totalRecords":3,"records":[{"id":3,"title":"Harbor"}]}"#
		let updated = #"{"page":2,"pageSize":2,"totalRecords":3,"records":[{"id":3,"title":"Port"}]}"#
		let empty = #"{"page":1,"pageSize":2,"totalRecords":0,"records":[]}"#
		let transport = QueueTransport([first, last, first, updated, empty])
		let queue = try await model(transport)
		await queue.load()
		await queue.load(page: 2)
		var pending = await transport.suspendNextResponse().makeAsyncIterator()
		let refresh = Task { await queue.load() }
		let response = try #require(await pending.next())
		queue.selected = 3
		response.resume()
		await refresh.value
		#expect(queue.items?.map(\.id) == [1, 2])
		#expect(queue.selectedItem?.heading == "Harbor")
		await queue.load(page: 2)
		#expect(queue.selectedItem?.heading == "Port")
		await queue.load()
		#expect(queue.selected == 3)
		#expect(queue.selectedItem == nil)
	}

	@Test(arguments: [false, true]) @MainActor
	func rewindToMiddleRebuildsThePrefixAndClearsRemovedInspection(exactMultiple: Bool) async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":6,"records":[{"id":1},{"id":2}]}"#
		let second = #"{"page":2,"pageSize":2,"totalRecords":6,"records":[{"id":3},{"id":4}]}"#
		let third = #"{"page":3,"pageSize":2,"totalRecords":6,"records":[{"id":5},{"id":6}]}"#
		let shifted = #"{"page":1,"pageSize":2,"totalRecords":5,"records":[{"id":2},{"id":3}]}"#
		let rewind = #"{"page":2,"pageSize":2,"totalRecords":5,"records":[{"id":4},{"id":5}]}"#
		let tail = #"{"page":3,"pageSize":2,"totalRecords":5,"records":[{"id":6}]}"#
		// Removing 1 and 6 leaves two full pages, even if the total still says five.
		let transport = QueueTransport([first, second, third, rewind, shifted, rewind, exactMultiple ? rewind : tail])
		let queue = try await model(transport)
		for page in 1...3 { await queue.load(page: page) }
		queue.selected = 1
		try #require(queue.selectedItem?.id == 1)
		await queue.load(page: 4)
		let expected = exactMultiple ? [2, 3, 4, 5] : [2, 3, 4, 5, 6]
		#expect(queue.items?.map(\.id) == expected)
		#expect(queue.failedPage == nil)
		#expect(queue.selected == 1)
		#expect(queue.selectedItem == nil)
		#expect(queue.nextPage == nil)
		#expect(queue.problem == nil)
		let requests = await transport.requests
		let pages = requests.map { query in
			URLComponents(string: "?" + query)?.queryItems?.first { $0.name == "page" }?.value
		}
		#expect(pages == ["1", "2", "3", "4", "1", "2", "3"])
	}

	@Test @MainActor func failedRebuildKeepsTheLastSnapshotAndRetriesFromPageOne() async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":4,"records":[{"id":1},{"id":2}]}"#
		let last = #"{"page":2,"pageSize":2,"totalRecords":4,"records":[{"id":3},{"id":4}]}"#
		let rewind = #"{"page":1,"pageSize":2,"totalRecords":3,"records":[{"id":2},{"id":3}]}"#
		let retry = #"{"page":1,"pageSize":2,"totalRecords":1,"records":[{"id":3}]}"#
		let queue = try await model(QueueTransport([first, last, rewind, nil, retry]))
		await queue.load()
		await queue.load(page: 2)
		queue.selected = 1
		await queue.load(page: 3)
		#expect(queue.items?.map(\.id) == [1, 2, 3, 4])
		#expect(queue.problem == .offline)
		#expect(queue.failedPage == 1)
		await queue.load()
		#expect(queue.items?.map(\.id) == [3])
		#expect(queue.selectedItem == nil)
		#expect(queue.problem == nil)
	}

	@Test @MainActor func exactMultipleStopsAtServerRewindWithoutLosingLoadedPages() async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":4,"records":[{"id":1},{"id":2}]}"#
		let last = #"{"page":2,"pageSize":2,"totalRecords":4,"records":[{"id":3},{"id":4}]}"#
		let transport = QueueTransport([first, last, last, first, last])
		let queue = try await model(transport)
		await queue.load()
		await queue.load(page: 2)
		await queue.load(page: 3)
		#expect(queue.items?.map(\.id) == [1, 2, 3, 4])
		#expect(queue.nextPage == nil)
		#expect(queue.problem == nil)
	}

	@Test @MainActor func rewindAndRepeatedPagesDoNotLoopOrDuplicateRows() async throws {
		let first = #"{"page":1,"pageSize":2,"totalRecords":8,"records":[{"id":1},{"id":2}]}"#
		let repeatPage = #"{"page":2,"pageSize":2,"totalRecords":8,"records":[{"id":1},{"id":2}]}"#
		let rewind = #"{"page":1,"pageSize":2,"totalRecords":1,"records":[{"id":2}]}"#
		let queue = try await model(QueueTransport([first, repeatPage, first, rewind]))
		await queue.load()
		await queue.load(page: 2)
		#expect(queue.items?.map(\.id) == [1, 2])
		#expect(queue.nextPage == nil)
		await queue.load()
		await queue.load(page: 2)
		#expect(queue.items?.map(\.id) == [2])
		#expect(queue.nextPage == nil)
	}

	@Test @MainActor func changedOutputBytesPreventRemoval() async throws {
		func row(_ path: String) -> String {
			page(#"{"id":3,"status":"paused","movieId":7,"downloadId":"sample","outputPath":"\#(path)"}"#)
		}
		let spy = QueueTransport([row("/Caf\u{e9}"), row("/Cafe\u{301}")])
		let queue = try await model(spy)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.remove(.init(client: .delete)), selection: [3])
		#expect(review.results == [3: .stale])
		#expect(await spy.writes.isEmpty)
		#expect(queue.session.commands.uncertainRemovals.isEmpty)
	}

	@Test(arguments: [true, false]) @MainActor
	func unresolvedRemovalRequiresAcknowledgement(lost: Bool) async throws {
		let start = page(active)
		let spy = QueueTransport([start, start, lost ? nil : "", nil])
		let queue = try await model(spy)
		await queue.load()
		let rows = try #require(queue.items)
		let commands = queue.session.commands
		let review = QueueReview(queue: queue, rows: rows)
		var waiting = await spy.suspendNextResponse().makeAsyncIterator()
		let submit = Task { await review.confirm(.remove(.init()), selection: [3]) }
		let gate = try #require(await waiting.next())
		let competing = CommandJobs.QueueRemoval(id: UUID(), rows: rows)
		#expect(!commands.reserve(competing))
		gate.resume()
		await submit.value
		#expect(review.reply == (lost ? .uncertain : .accepted))
		let retry = QueueReview(queue: queue, rows: rows)
		await retry.confirm(.remove(.init()), selection: [3])
		#expect(retry.results == [3: .busy])
		#expect(await spy.writes.count == 1)
		let unresolved = try #require(commands.uncertainRemovals.first)
		commands.acknowledge(unresolved)
		#expect(commands.reserve(competing))
		commands.finish(competing, submitted: [], unresolved: [])
	}

	@Test @MainActor func invalidationDuringCredentialStopsBulkRemoval() async throws {
		let start = page(pending, other)
		let spy = QueueTransport([start, start, page()])
		let queue = try await model(spy)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let tick = ManualTick()
		queue.session.mutationCredentialWait = { await tick.wait() }
		let submit = Task {
			defer { tick.ticks.continuation.finish() }
			await review.confirm(.remove(.init()), selection: [1, 2])
		}
		let gate = try await tick.next()
		queue.session.mutationCredentialWait = nil
		queue.invalidateActivity()
		gate.resume()
		await submit.value
		#expect(await spy.writes.isEmpty)
		#expect(review.reply == .none)
		#expect(review.results == [1: .notSent, 2: .notSent])
	}
}

extension QueueTests {
	@Test(arguments: [QueueAction.grab, .remove(.init())]) @MainActor
	func competingModelsReservePendingMovieBeforePreflight(action: QueueAction) async throws {
		let start = page(pending, related)
		let transport = QueueTransport([start, start, start, "", page()])
		let queue = try await model(transport)
		let sibling = MovieQueue.Model(session: queue.session, pageSize: 2)
		await queue.load()
		await sibling.load()
		let first = QueueReview(queue: queue, rows: try #require(queue.items))
		let rows = try #require(sibling.items)
		var gate = await transport.suspendNextResponse().makeAsyncIterator()
		let task = Task { await first.confirm(action, selection: [1]) }
		let resume = try #require(await gate.next())
		for competing in [QueueAction.grab, .remove(.init())] {
			for id in [1, 4] {
				let rival = QueueReview(queue: sibling, rows: rows)
				await rival.confirm(competing, selection: [id])
				#expect(rival.results == [id: .busy])
			}
		}
		#expect(await transport.requests.count == 3)
		resume.resume()
		await task.value
		#expect(first.results == [1: .absent, 4: .absent])
		#expect(await transport.writes.count == 1)
		#expect(queue.session.commands.uncertainRemovals.isEmpty)
	}

	@Test @MainActor func lostReplyReservesOnlySubmittedRowsUntilAbsence() async throws {
		let transport = QueueTransport([page(active, pending), page(pending), nil, nil, page()])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.remove(.init()), selection: [1, 3])
		#expect(review.reply == .uncertain)
		#expect(review.results == [1: .unknown, 3: .stale])
		let commands = queue.session.commands
		#expect(commands.uncertainRemovals.flatMap(\.rows).map(\.id) == [1])
		#expect(!commands.sourceBusy(ImportSourceReservation(downloadID: "sample", paths: ["/Inbox"])))
		await review.recheck()
		#expect(review.results == [1: .absent, 3: .stale])
		#expect(commands.uncertainRemovals.isEmpty)
		#expect(await transport.writes.count == 1)
	}

	@Test(arguments: [false, true]) @MainActor
	func readbackReleasesAbsentRowsEvenAfterLostReply(lost: Bool) async throws {
		let start = page(active, other)
		let transport = QueueTransport([start, start, lost ? nil : "{}", page(active)])
		let queue = try await model(transport)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.remove(.init()), selection: [2, 3])
		#expect(review.results == [2: .absent, 3: .present])
		let commands = queue.session.commands
		#expect(commands.uncertainRemovals.flatMap(\.rows).map(\.id) == [3])
		#expect(commands.sourceBusy(ImportSourceReservation(downloadID: "sample", paths: ["/Inbox"])))
		#expect(await transport.writes.count == 1)
	}
}

private actor DownloadConflictTransport: RadarrTransport {
	private(set) var writes: [String] = []

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let body: String
		switch (request.httpMethod, url.lastPathComponent) {
		case ("GET", "history"):
			body = """
				{"page":1,"pageSize":2,"totalRecords":1,"records":[
				{"id":9,"movieId":7,"movie":{"id":7},"downloadId":"ABC","eventType":"grabbed"}]}
				"""
		case ("GET", "queue"):
			body = """
				{"page":1,"pageSize":2,"totalRecords":1,"records":[
				{"id":3,"movieId":7,"status":"paused","downloadId":"abc"}]}
				"""
		default:
			writes.append(url.path)
			body = "{}"
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

extension QueueTests {
	@Test(.timeLimit(.minutes(1)), arguments: [false, true]) @MainActor
	func sameDownloadExcludesCompetingWriteDuringCredentials(historyFirst: Bool) async throws {
		let spy = DownloadConflictTransport()
		let queue = try await model(spy)
		let history = MovieHistory.Model(session: queue.session, pageSize: 2)
		await queue.load()
		await history.load()
		let event = try #require(history.items?.first)
		try #require(history.canMark(event.id))
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let action = QueueAction.remove(.init(block: .block))
		let tick = ManualTick()
		queue.session.mutationCredentialWait = { await tick.wait() }
		let first = Task {
			defer { tick.ticks.continuation.finish() }
			if historyFirst { await history.markFailed(event) } else { await review.confirm(action, selection: [3]) }
		}
		let gate = try await tick.next()
		queue.session.mutationCredentialWait = nil
		if historyFirst {
			await review.confirm(action, selection: [3])
			#expect(review.results == [3: .busy])
		} else {
			#expect(!history.canMark(event.id))
			await history.markFailed(event)
			#expect(history.outcome(event.id) == nil)
		}
		#expect(await spy.writes.isEmpty)
		gate.resume()
		await first.value
		let endpoint = historyFirst ? "history/failed/9" : "queue/3"
		#expect(await spy.writes == ["/movies/api/v3/\(endpoint)"])
	}
}
