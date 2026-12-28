import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

private func job(_ name: String, interval: Int = 5, prev: String = "0001-01-01") throws -> ScheduledJob {
	let json = """
		{"id":2,"taskName":"\(name)","name":"Translated","interval":\(interval),
		"lastExecution":"\(prev)","nextExecution":"2024-01-01T00:00:00Z"}
		"""
	return try JSONDecoder().decode(ScheduledJob.self, from: Data(json.utf8))
}
@Test func tasksUseStableIdentifiers() throws {
	let now = Date(timeIntervalSince1970: 1_800_000_000)
	let cleanup = try job("CleanUpRecycleBin")
	#expect(cleanup.state(at: now) == "Never run")
	let op = try #require(cleanup.operation)
	#expect(SearchCommand.maintenance(op).name == "CleanUpRecycleBin")
	#expect(try job("Mystery").operation == nil)
	#expect(try job("RssSync", interval: 0).state(at: now) == "Disabled")
	#expect(try job("RssSync", prev: "2023-01-01T00:00:00Z").state(at: now) == "Overdue")
}

@MainActor @Test func activeTaskOrDismissedReviewDoesNotSubmit() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			#expect(request.httpMethod == "GET")
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(#"[{"id":11,"name":"CleanUpRecycleBin","status":"started"}]"#.utf8), response)
		})
	let suite = UUID().uuidString
	let defaults = try #require(UserDefaults(suiteName: suite))
	defer { defaults.removePersistentDomain(forName: suite) }
	let jobs = Jobs(id: UUID(), client: client, defaults: defaults)
	let model = TaskCenter()
	let cleanup = try job("CleanUpRecycleBin")
	model.pending = cleanup
	model.pending = nil
	#expect(jobs.jobs.isEmpty)
	await model.run(cleanup, client: client, jobs: jobs)
	#expect(model.active(cleanup, jobs: jobs))
	#expect(model.warning != nil)
}
