import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor CalendarTransport: RadarrTransport {
	private var dates: [String?]
	private var hold = false
	private var pending: CheckedContinuation<Void, Never>?

	init(dates: [String?] = ["2026-03-08", "2026-03-24", nil, "2026-03-25", nil]) {
		self.dates = dates
	}

	func suspendNext() { hold = true }

	func takeResponse() async throws -> CheckedContinuation<Void, Never> {
		let deadline = ContinuousClock.now + .seconds(5)
		defer {
			hold = false
			pending?.resume()
			pending = nil
		}
		while pending == nil && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		let response = try #require(pending)
		pending = nil
		return response
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if url.lastPathComponent == "tag" { throw URLError(.notConnectedToInternet) }
		#expect(url.lastPathComponent == "calendar")
		if hold {
			hold = false
			await withCheckedContinuation { pending = $0 }
		}
		guard !dates.isEmpty, let date = dates.removeFirst() else { throw URLError(.notConnectedToInternet) }
		let json = #"[{"id":9,"title":"Harbor","inCinemas":"\#(date)","tags":[7]}]"#
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(json.utf8), response)
	}
}

@Suite(.tags(.radarrCalendar)) @MainActor struct ReleaseCalendarModelTests {
	private func makeModel(_ transport: CalendarTransport = CalendarTransport()) async throws -> ReleaseCalendar.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let date = try Date("2026-03-08T12:00:00Z", strategy: .iso8601)
		return ReleaseCalendar.Model(session: session, now: date)
	}

	@Test func movedReleaseReplacesOriginalAndRefreshFailureKeepsDestination() async throws {
		let model = try await makeModel()
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let query = model.query(calendar)
		await model.load(query)
		let original = try #require(model.events?.first)
		await model.loadTags()
		#expect(model.tagsFailed)
		#expect(model.events?.count == 1)
		await model.load(query, more: true)
		#expect(model.events?.map(\.id) == [original.id])
		let moved = try #require(model.events?.first)
		#expect(calendar.component(.day, from: moved.day) == 24)
		model.open(moved)
		#expect(model.selectedMovie == 9)
		await model.load(query)
		#expect(model.failed && model.problem != nil)
		#expect(model.selectedMovie == 9)
		#expect(model.events?.first?.day == moved.day)
		await model.load(query)
		#expect(!model.failed && model.problem == nil)
		let fresh = try #require(model.events?.first)
		#expect(calendar.component(.day, from: fresh.day) == 25)
		model.mode = .week
		await model.load(model.query(calendar))
		#expect(model.failed && model.events == nil)
	}

	@Test func pagingDoesNotRepairFailedRefreshOrEnableExport() async throws {
		let transport = CalendarTransport(dates: ["2026-03-08", nil, "2026-03-24", "2026-03-25"])
		let model = try await makeModel(transport)
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let query = model.query(calendar)
		await model.load(query)
		#expect(model.exportRows(query)?.count == 1)
		await model.load(query)
		#expect(model.failed && model.exportRows(query) == nil)
		model.problem = nil
		await model.load(query, more: true)
		let end = try #require(model.end)
		#expect(end > query.range.upperBound)
		#expect(model.visible(query)?.count == 1)
		#expect(model.failed && model.exportRows(query) == nil)
		#expect(!model.retryPage)
		await model.load(query, more: model.retryPage)
		#expect(!model.failed && model.end == end)
		let fresh = try #require(model.exportRows(query)?.first)
		#expect(calendar.component(.day, from: fresh.day) == 25)
	}

	@Test func successfulPageRetryClearsPageOnlyFailure() async throws {
		let model = try await makeModel(CalendarTransport(dates: ["2026-03-08", nil, "2026-03-24"]))
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let query = model.query(calendar)
		await model.load(query)
		await model.load(query, more: true)
		#expect(model.failed && model.retryPage)
		await model.load(query, more: model.retryPage)
		#expect(!model.failed && model.problem == nil)
		let row = try #require(model.exportRows(query)?.first)
		#expect(calendar.component(.day, from: row.day) == 24)
	}

	@Test func cancelledSuspendedPageIgnoresLateSuccess() async throws {
		let transport = CalendarTransport()
		let model = try await makeModel(transport)
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let query = model.query(calendar)
		await model.load(query)
		let original = try #require(model.events?.first)
		await transport.suspendNext()
		let page = Task { await model.load(query, more: true) }
		defer { page.cancel() }
		let response = try await transport.takeResponse()
		#expect(model.busy)
		page.cancel()
		response.resume()
		await page.value
		#expect(model.events?.first?.day == original.day)
		#expect(model.end == query.range.upperBound)
		#expect(!model.busy && !model.failed && model.problem == nil)
	}

	@Test func cancelledReadCannotReplaceCurrentWindow() async throws {
		let model = try await makeModel()
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let query = model.query(calendar)
		await model.load(query)
		let original = try #require(model.events?.first)
		let cancelled = Task { await model.load(query, more: true) }
		cancelled.cancel()
		await cancelled.value
		#expect(model.events?.first?.day == original.day)
		#expect(model.problem == nil)
		#expect(!model.busy)
	}

	@Test func invalidatedSessionNeverReusesEventsOrOpensDetail() async throws {
		let model = try await makeModel()
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = .gmt
		let query = model.query(calendar)
		await model.load(query)
		let row = try #require(model.events?.first)
		model.session.invalidateForRemoval(removed: true)
		await model.load(query)
		model.open(row)
		#expect(model.events == nil)
		#expect(model.selectedMovie == nil)
	}
}
