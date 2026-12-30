import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor CalendarTransport: RadarrTransport {
	var dates: [String?] = ["2026-03-08", "2026-03-24", nil, "2026-03-25", nil]

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if url.lastPathComponent == "tag" { throw URLError(.notConnectedToInternet) }
		#expect(url.lastPathComponent == "calendar")
		guard !dates.isEmpty, let date = dates.removeFirst() else { throw URLError(.notConnectedToInternet) }
		let json = #"[{"id":9,"title":"Harbor","inCinemas":"\#(date)","tags":[7]}]"#
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(json.utf8), response)
	}
}

@Suite @MainActor struct ReleaseCalendarModelTests {
	private func makeModel() async throws -> ReleaseCalendar.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: CalendarTransport())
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
