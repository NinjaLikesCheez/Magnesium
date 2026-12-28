import Foundation
import SonarrAPI
import Synchronization
import Testing

@testable import SonarrUI

@MainActor @Test func reconcileQueuedCommandAfterReopening() async throws {
	let requests = Mutex<[String]>([])
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let method = request.httpMethod ?? ""
			requests.withLock { $0.append(method) }
			let json: String
			switch method {
			case "POST": json = #"{"id":7,"name":"EpisodeSearch","status":"queued"}"#
			case "DELETE": throw Failure.server(409)
			default:
				json = url.lastPathComponent == "7" ? #"{"id":7,"name":"EpisodeSearch","status":"started"}"# : "[]"
			}
			return (
				Data(json.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let id = UUID()
	defer { UserDefaults.standard.removeObject(forKey: Jobs.key(id)) }
	let jobs = Jobs(id: id, client: client, defaults: .standard)
	await jobs.submit(.episodes([1]))
	await jobs.submit(.episodes([1]))
	await jobs.cancel(7)
	#expect(jobs.jobs[7]?.status == "started")
	let restored = Jobs(id: id, client: client, defaults: .standard)
	await restored.refresh()
	await restored.cancel(7)
	#expect(restored.jobs[7]?.status == "started")
	#expect(requests.withLock { $0 } == ["POST", "DELETE", "GET", "GET", "GET"])
}

@MainActor @Test(arguments: ["failed", "cancelled", "completed"])
func terminalJobs(_ status: String) async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let json =
				request.httpMethod == "POST"
				? #"{"id":1,"name":"SeriesSearch","status":"queued"}"#
				: #"[{"id":1,"name":"SeriesSearch","status":"\#(status)"}]"#
			return (
				Data(json.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let jobs = Jobs(id: UUID(), client: client, defaults: .standard)
	await jobs.submit(.series(8))
	await jobs.watch { throw CancellationError() }
	#expect(!jobs.busy(.series(8)))
	#expect(jobs.jobs[1]?.status == status)
}
