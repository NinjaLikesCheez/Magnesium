import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor EventSource: RadarrTransport, RadarrEventTransport {
	private var stream: AsyncStream<RadarrEvent>.Continuation?
	private(set) var starts = 0
	private(set) var stops = 0
	private(set) var delivered = 0

	let gate = AsyncStream.makeStream(of: Void.self)
	private(set) var reads = 0

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		#expect(request.httpMethod == "GET")
		reads += 1
		let id = reads
		if id == 1 { for await _ in gate.stream { break } }
		let rows = #"[{"id":\#(id),"title":"Harbor"}]"#
		let body = url.lastPathComponent == "movie" ? rows
			: #"{"page":1,"pageSize":50,"totalRecords":1,"records":\#(rows)}"#
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}

	func listen(_ request: URLRequest, receive: @Sendable (RadarrEvent) async -> Void) async throws {
		let pair = AsyncStream.makeStream(of: RadarrEvent.self)
		stream = pair.continuation
		starts += 1
		defer { stops += 1 }
		for await event in pair.stream {
			await receive(event)
			delivered += 1
		}
	}

	func burst() { for _ in 0..<100 { stream?.yield(.movie) } }
	func connect() { stream?.yield(.connected) }
	func emit(_ event: RadarrEvent) { stream?.yield(event) }
	func drop() { stream?.finish() }
}

@MainActor private final class UpdateClock {
	var alarms: [Duration: AsyncStream<Void>.Continuation] = [:]

	func sleep(_ duration: Duration) async throws {
		let pair = AsyncStream.makeStream(of: Void.self)
		alarms[duration] = pair.continuation
		for await _ in pair.stream { break }
		try Task.checkCancellation()
	}

	func advance(_ duration: Duration) { alarms.removeValue(forKey: duration)?.yield(()) }
}

@Suite(.serialized) @MainActor struct RadarrUpdatesTests {
	private func eventually(
		sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () async -> Bool
	) async throws {
		let deadline = ContinuousClock.now + .seconds(60)
		while !(await condition()) {
			try #require(ContinuousClock.now < deadline, sourceLocation: sourceLocation)
			try await Task.sleep(for: .milliseconds(5))
		}
	}

	private func configured(_ source: EventSource, _ clock: UpdateClock) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: source,
			updateSleep: { try await clock.sleep($0) })
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		try #require(form.save())
		return session
	}

	@Test(arguments: [false, true]) func movieBurstDuringInitialReadReplacesStaleRows(wanted: Bool) async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		let library = Movies.Model(session: session, defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
		let missing = WantedMovies.Model(session: session)
		let initial = Task {
			if wanted { await missing.load() } else { await library.refresh() }
		}
		var blocked = false
		let reader = Task {
			await session.updates.watch(.movies, busy: {
				blocked = wanted ? missing.loading : library.liveRefreshBlocked
				return blocked
			}, refresh: {
				if wanted { await missing.refreshVisible() } else { await library.refreshVisible() }
			})
		}
		defer { source.gate.continuation.finish(); reader.cancel(); initial.cancel() }
		try await eventually { await source.starts == 1 }
		try await eventually { await source.reads == 1 }
		await source.burst()
		try await eventually { await source.delivered == 100 && clock.alarms[.seconds(1)] != nil }
		clock.advance(.seconds(1))
		try await eventually { blocked }
		#expect(await source.reads == 1)
		source.gate.continuation.finish()
		await initial.value
		try await eventually { (wanted ? missing.movies : library.movies)?.first?.id == 2 }
		#expect(await source.reads == 2)
	}

	@Test func collectionEventRevokesOnlyCollectionApprovalBeforeBatchDelivery() async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		let reader = Task { await session.updates.watch(.commands) { Issue.record("Premature refresh") } }
		defer { reader.cancel() }
		try await eventually { await source.starts == 1 }
		let before = session.collectionActivity
		await source.emit(.collection)
		try await eventually { await source.delivered == 1 }
		#expect(session.collectionActivity != before)
		#expect(session.activityRevision == before.shared)
	}

	@Test(arguments: [RadarrEvent.queue, .movie])
	func eachEventRevokesActivityBeforeBatchDelivery(_ event: RadarrEvent) async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		let queue = MovieQueue.Model(session: session)
		let initial = Task { await queue.load() }
		let reader = Task { await session.updates.watch(.queue) { Issue.record("Premature refresh") } }
		defer { source.gate.continuation.finish(); reader.cancel(); initial.cancel() }
		try await eventually { await source.starts == 1 }
		try await eventually { await source.reads == 1 }
		for count in 1...2 {
			let before = session.activityRevision
			await source.emit(event)
			try await eventually { await source.delivered == count }
			#expect(before != session.activityRevision)
			source.gate.continuation.finish()
			await initial.value
			#expect(queue.activityItems == nil)
			await queue.load()
			#expect(queue.activityItems?.first?.id == count + 1)
		}
	}

	@Test func repeatedBatchesDuringReviewDrainOnceWithoutAnotherEvent() async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		let queue = MovieQueue.Model(session: session)
		queue.reviewing = true
		var blocked = false
		var reads = 0
		var batches = 0
		let reader = Task {
			await session.updates.watch(.queue, busy: {
				blocked = queue.reviewing
				return queue.loading || queue.reviewing
			}, refresh: { reads += 1 })
		}
		let witness = Task { await session.updates.watch(.calendar) { batches += 1 } }
		defer { reader.cancel(); witness.cancel() }
		try await eventually { await source.starts == 1 && session.updates.count == 2 }
		for batch in 1...2 {
			await source.connect()
			try await eventually { clock.alarms[.seconds(1)] != nil }
			clock.advance(.seconds(1))
			try await eventually { batches == batch && blocked }
		}
		#expect(reads == 0)
		queue.reviewing = false
		try await eventually { reads == 1 }
		queue.reviewing = true
		await source.connect()
		try await eventually { clock.alarms[.seconds(1)] != nil }
		clock.advance(.seconds(1))
		try await eventually { batches == 3 && blocked }
		reader.cancel()
		await reader.value
		queue.reviewing = false
		#expect(reads == 1)
	}

	@Test func openHubWithOnlyKeepalivesReconcilesWithoutResubscribing() async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		var reads = 0
		let reader = Task { await session.updates.watch(.queue) { reads += 1 } }
		defer { reader.cancel() }
		try await eventually { await source.starts == 1 }
		await source.connect()
		try await eventually { clock.alarms[.seconds(1)] != nil }
		clock.advance(.seconds(1))
		try await eventually { reads == 1 }
		// Keepalives and unknown messages produce no decoded events.
		for expected in 2...3 {
			try await eventually { clock.alarms[.seconds(120)] != nil }
			let before = session.activityRevision
			clock.advance(.seconds(120))
			try await eventually { reads == expected }
			#expect(before.queue != session.activityRevision.queue)
			#expect(before.movie != session.activityRevision.movie)
		}
		#expect(await source.starts == 1)
		#expect(await source.stops == 0)
		reader.cancel()
		await reader.value
		try await eventually { await source.stops == 1 }
		clock.advance(.seconds(120))
		#expect(reads == 3)
	}

	@Test func sharedSubscriptionCoalescesAndPollsOnlyUntilReconnect() async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		var calendar = 0
		var queue = 0
		let first = Task { await session.updates.watch(.calendar) { calendar += 1 } }
		let second = Task { await session.updates.watch(.queue) { queue += 1 } }
		defer { first.cancel(); second.cancel() }
		try await eventually { await source.starts == 1 && session.updates.count == 2 }
		await source.burst()
		try await eventually { await source.delivered == 100 && clock.alarms[.seconds(1)] != nil }
		clock.advance(.seconds(1))
		try await eventually { calendar == 1 }
		#expect(queue == 0)
		await source.drop()
		try await eventually { clock.alarms[.seconds(30)] != nil }
		let before = session.activityRevision
		clock.advance(.seconds(30))
		try await eventually { await source.starts == 2 && queue == 1 && calendar == 2 }
		#expect(before.queue != session.activityRevision.queue)
		#expect(before.movie != session.activityRevision.movie)
		await source.connect()
		try await eventually { clock.alarms[.seconds(1)] != nil }
		clock.advance(.seconds(1))
		try await eventually { queue == 2 && calendar == 3 }
		first.cancel()
		await first.value
		#expect(await source.stops == 1)
		second.cancel()
		await second.value
		try await eventually { await source.stops == 2 }
		#expect(session.updates.count == 0)
	}

	@Test func backgroundDuringFallbackCancelsTimerAndPreventsReconnect() async throws {
		let source = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		let reader = Task { await session.updates.watch(.collections) { Issue.record("Inactive poll") } }
		defer { reader.cancel() }
		try await eventually { await source.starts == 1 }
		await source.drop()
		try await eventually { clock.alarms[.seconds(30)] != nil }
		reader.cancel()
		await reader.value
		clock.advance(.seconds(30))
		#expect(session.updates.count == 0)
		#expect(await source.starts == 1)
	}

	@Test func backgroundAndForgetDiscardPendingWorkWithoutStoppingSibling() async throws {
		let source = EventSource()
		let sibling = EventSource()
		let clock = UpdateClock()
		let session = try await configured(source, clock)
		let other = try await configured(sibling, UpdateClock())
		let updates = session.updates
		let first = Task { await updates.watch(.movies) { Issue.record("Stale delivery") } }
		let second = Task { await other.updates.watch(.movies) { Issue.record("Cross-installation delivery") } }
		defer { first.cancel(); second.cancel() }
		try await eventually { await source.starts == 1 }
		try await eventually { await sibling.starts == 1 }
		await source.burst()
		try await eventually { clock.alarms[.seconds(1)] != nil }
		first.cancel()
		await first.value
		clock.advance(.seconds(1))
		let resumed = Task { await updates.watch(.movies) { Issue.record("Forgotten delivery") } }
		defer { resumed.cancel() }
		try await eventually { await source.starts == 2 }
		try #require(ConnectionForm.Model(session: session).forget())
		try await eventually { await source.stops == 2 && updates.count == 0 }
		#expect(await sibling.stops == 0)
		#expect(session.updates !== updates)
	}
}
