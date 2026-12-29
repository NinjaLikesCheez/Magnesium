import Foundation
import SonarrAPI
import Synchronization
import Testing

@testable import SonarrUI

private func blockFixture() throws -> (Client, () -> Int) {
	let removed = Mutex<Set<Int>>([])
	let clears = Mutex(0)
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let json: String
			switch request.httpMethod {
			case "DELETE":
				if url.path == "/api/v3/blocklist/bulk" {
					let data = try #require(request.httpBody)
					let body = try JSONDecoder().decode([String: [Int]].self, from: data)
					#expect(body == ["ids": [2, 3]])
					removed.withLock { $0.formUnion(body["ids"] ?? []) }
				} else {
					#expect(url.path == "/api/v3/blocklist/1")
					_ = removed.withLock { $0.insert(1) }
				}
				json = "{}"
			case "POST":
				#expect(url.path == "/api/v3/command")
				let data = try #require(request.httpBody)
				let body = try JSONDecoder().decode([String: String].self, from: data)
				#expect(body == ["name": "ClearBlocklist"])
				clears.withLock { $0 += 1 }
				json = #"{"id":11,"name":"ClearBlocklist","status":"failed"}"#
			default:
				#expect(url.path == "/api/v3/blocklist")
				let query = url.query ?? ""
				let filtered = query.contains("seriesIds=7")
				if filtered {
					#expect(query.contains("protocols=torrent"))
					#expect(query.contains("sortKey=series.sortTitle"))
				}
				let ids = removed.withLock { Set(filtered ? [1] : [1, 2, 3, 4]).subtracting($0).sorted() }
				let rows = ids.map { #"{"id":\#($0),"seriesId":\#($0 == 1 ? 7 : 8)}"# }.joined(separator: ",")
				json = #"{"page":1,"pageSize":30,"totalRecords":\#(ids.count),"records":[\#(rows)]}"#
			}
			return (Data(json.utf8), response)
		})
	return (client, { clears.withLock { $0 } })
}

@MainActor @Test func filteredBlocklistRemovalsAndFailedClear() async throws {
	let (client, count) = try blockFixture()
	let suite = UUID().uuidString
	let defaults = try #require(UserDefaults(suiteName: suite))
	defer { defaults.removePersistentDomain(forName: suite) }
	let jobs = Jobs(id: UUID(), client: client, defaults: defaults)
	let model = Blocklist()
	model.filter.series = 7
	model.filter.order = .series
	model.filter.transport = "torrent"
	await model.load(client, reset: true)
	#expect(model.pages.total == 1)
	await model.removeOne(1, client: client, jobs: jobs)
	#expect(model.pages.total == 0)
	model.filter = BlockFilter()
	await model.load(client, reset: true)
	#expect(model.pages.rows.map(\.id) == [2, 3, 4])
	model.review = .remove([3, 2])
	await model.confirm(client, jobs: jobs)
	#expect(model.pages.total == 1)
	model.review = .clear
	model.review = nil
	await model.confirm(client, jobs: jobs)
	#expect(count() == 0)
	model.review = .clear
	await model.confirm(client, jobs: jobs)
	#expect(count() == 1)
	#expect(jobs.jobs[11]?.status == "failed")
	#expect(model.pages.rows.map(\.id) == [4])
}
