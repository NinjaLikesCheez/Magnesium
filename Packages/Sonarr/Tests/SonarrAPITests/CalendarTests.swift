import Foundation
import SonarrAPI
import Testing

private func calendarClient(_ body: String, check: @escaping @Sendable (URLRequest) -> Void) throws -> Client {
	try Client(
		address: "https://example.invalid/proxy/tv", key: { UUID().uuidString },
		transport: { request in
			check(request)
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		})
}
@Test(.tags(.sonarrSchedule)) func agendaDefersToSonarrMonitoringAndSendsBounds() async throws {
	let start = Date(timeIntervalSince1970: 0)
	let client = try calendarClient("[]") { request in
		#expect(request.url?.path == "/proxy/tv/api/v3/calendar")
		let query = request.url?.query ?? ""
		#expect(query.contains("unmonitored=false"))
		#expect(query.contains("includeSeries=true"))
		#expect(query.contains("start=1970-01-01"))
		#expect(query.contains("end=1970-01-02"))
		#expect(request.httpMethod == "GET")
	}
	_ = try await client.airings(in: start..<start.addingTimeInterval(86400), filter: ScheduleFilter())
}
@Test(.tags(.sonarrSchedule)) func privateFeedUsesHeaderAndReturnsOnlyCalendarBytes() async throws {
	let file = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n"
	let client = try calendarClient(file) { request in
		let secret = request.value(forHTTPHeaderField: "X-Api-Key") ?? ""
		#expect(!secret.isEmpty)
		#expect(request.url?.absoluteString.contains(secret) == false)
		#expect(request.url?.path == "/proxy/tv/feed/v3/calendar/sonarr.ics")
		let query = request.url?.query ?? ""
		let expected = [
			"unmonitored=true", "tags=2,5", "premieresOnly=true", "pastDays=3", "futureDays=30", "asAllDay=true",
		]
		for value in expected {
			#expect(query.contains(value))
		}
	}
	var options = FeedOptions(filter: ScheduleFilter())
	options.allDay = true
	options.pastDays = 3
	options.futureDays = 30
	options.filter.tags = [5, 2]
	options.filter.unmonitored = true
	options.filter.premieresOnly = true
	let result = try await client.calendarFile(options)
	#expect(result == Data(file.utf8))
}
@Test(.tags(.sonarrSchedule)) func rejectsReflectedCredentialsAndNonCalendarPayloads() async throws {
	let secret = UUID().uuidString
	let client = try Client(
		address: "https://example.invalid", key: { secret },
		transport: { request in
			let url = try #require(request.url)
			let body = "BEGIN:VCALENDAR\r\nSUMMARY:\(secret.prefix(8))\r\n \(secret.dropFirst(8))\r\nEND:VCALENDAR"
			return (
				Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let options = FeedOptions(filter: ScheduleFilter())
	await #expect(throws: Failure.invalidResponse) { try await client.calendarFile(options) }
	let invalid = try calendarClient("not a calendar") { _ in }
	await #expect(throws: Failure.invalidResponse) { try await invalid.calendarFile(options) }
}
