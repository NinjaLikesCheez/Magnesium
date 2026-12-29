import Foundation
import SonarrAPI
import Synchronization
import Testing

@testable import SonarrUI

private let seriesFixture = """
	{"id":7,"title":"Sky","monitored":true,"qualityProfileId":5,"tags":[1,3],"path":"/shows/Sky",
	"seasons":[{"seasonNumber":0,"monitored":false},{"seasonNumber":1,"monitored":true}],
	"monitorNewItems":"all","addOptions":{"searchForMissingEpisodes":true}}
	"""
private let episodeFixture = """
	[{"id":12,"seasonNumber":1,"episodeNumber":1,"monitored":true,"hasFile":true},
	{"id":17,"seasonNumber":1,"episodeNumber":2,"monitored":false,"hasFile":false,"airDate":"2040-01-03"}]
	"""

private func monitoringClient(_ handle: @escaping @Sendable (URLRequest) throws -> (Int, String)) throws -> Client {
	try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			let (code, text) = try handle(request)
			let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
			return (Data(text.utf8), response)
		})
}
private func fields(_ request: URLRequest) throws -> [String: Any] {
	let bytes = try #require(request.httpBody)
	return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
}

@Test func selectedOnlyNeverStartsSearch() async throws {
	let requests = Mutex(0)
	let client = try monitoringClient { request in
		requests.withLock { $0 += 1 }
		#expect(request.url?.path == "/api/v3/episode/monitor")
		#expect(request.httpMethod == "PUT")
		let body = try fields(request)
		#expect(body["episodeIds"] as? [Int] == [12, 17])
		#expect(body["monitored"] as? Bool == true)
		#expect(body.count == 2)
		return (202, "[]")
	}
	try await client.monitor(seriesID: 7, change: .episodes([17, 12], true))
	await #expect(throws: Failure.invalidResponse) { try await client.monitor(seriesID: 7, change: .episodes([], false)) }
	#expect(requests.withLock { $0 } == 1)
}

@MainActor @Test func rejectedSpecialsWriteKeepsOtherSeasonsAndEpisodeState() async throws {
	let client = try monitoringClient { request in
		#expect(request.url?.path == "/api/v3/series/7")
		if request.httpMethod == "GET" { return (200, seriesFixture) }
		#expect(request.httpMethod == "PUT")
		let body = try fields(request)
		let seasons = try #require(body["seasons"] as? [[String: Any]])
		#expect(seasons.map { $0["monitored"] as? Bool } == [true, true])
		#expect(body["tags"] as? [Int] == [1, 3])
		#expect(body["addOptions"] == nil)
		return (400, #"[{"propertyName":"seasons"}]"#)
	}
	let library = Library(id: UUID(), client: client)
	let details = Details()
	details.metadata = try JSONDecoder().decode(Series.self, from: Data(seriesFixture.utf8))
	details.episodes = try JSONDecoder().decode([Episode].self, from: Data(episodeFixture.utf8))
	let result = await library.apply(.season(0, true), to: 7, details: details)
	#expect(!result && library.monitorMessage != nil)
	#expect(details.metadata?.seasons?.map(\.monitored) == [false, true])
	#expect(details.episodes?.map(\.monitored) == [true, false])
}

@Test func presetScopeAndNewSeasonPolicy() async throws {
	let client = try monitoringClient { request in
		if request.httpMethod == "GET" { return (200, seriesFixture) }
		let body = try fields(request)
		if request.httpMethod == "POST" {
			#expect(request.url?.path == "/api/v3/seasonpass")
			let scope = try #require(body["series"] as? [[String: Any]])
			#expect(scope.first?["id"] as? Int == 7)
			#expect(scope.first?["monitored"] == nil)
			#expect(body["monitoringOptions"] as? [String: String] == ["monitor": "monitorSpecials"])
		} else {
			#expect(request.url?.path == "/api/v3/series/7")
			#expect(body["monitorNewItems"] as? String == "none")
			#expect(body["monitored"] as? Bool == true)
		}
		return (202, "{}")
	}
	try await client.monitor(seriesID: 7, change: .preset(.monitorSpecials))
	try await client.monitor(seriesID: 7, change: .newSeasons(false))
}

@MainActor @Test func acceptedChangeRefreshesLibraryDetailsAndCalendarRevision() async throws {
	let client = try monitoringClient { request in
		switch request.url?.lastPathComponent {
		case "monitor": return (202, "[]")
		case "7": return (200, seriesFixture)
		case "episode": return (200, episodeFixture)
		default: Issue.record("Unexpected request"); return (404, "")
		}
	}
	let library = Library(id: UUID(), client: client)
	let before = library.monitoringRevision
	let details = Details()
	let result = await library.apply(.episodes([17], false), to: 7, details: details)
	#expect(result)
	#expect(library.monitoring.isEmpty)
	#expect(library.monitoringRevision != before)
	#expect(library.shows?.first?.id == 7)
	#expect(details.episodes?.last?.monitored == false)
}

@MainActor @Test func monitoringProgressIsScopedAndSerializesWritesWithinASeries() async throws {
	let gate = AsyncStream<Void>.makeStream()
	let requests = Mutex<[Int]>([])
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let ids = try #require(try fields(request)["episodeIds"] as? [Int])
			let first = try #require(ids.first)
			requests.withLock { $0.append(first) }
			if first == 12 {
				for await _ in gate.stream { break }
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
			return (Data("[]".utf8), response)
		})
	let library = Library(id: UUID(), client: client)
	let first = Task.immediate { await library.apply(.episodes([12, 17], true), to: 7) }
	#expect(library.isMonitoring(7, .episodes([17], false)))
	#expect(!library.isMonitoring(7, .episodes([18], true)))
	#expect(!library.isMonitoring(7, .series(true)))
	#expect(!library.isMonitoring(8, .episodes([12], true)))
	#expect(await library.apply(.episodes([17], false), to: 7) == false)

	let next = Task.immediate { await library.apply(.episodes([18], true), to: 7) }
	#expect(library.isMonitoring(7, .episodes([18], true)))
	await library.apply(.episodes([20], true), to: 8)
	#expect(!library.isMonitoring(8, .episodes([20], true)))
	#expect(!requests.withLock { $0.contains(18) })
	gate.continuation.finish()
	_ = await (first.value, next.value)
	#expect(requests.withLock { $0.sorted() } == [12, 18, 20])
	#expect(library.monitoring.isEmpty)
}

@MainActor @Test func seasonAndBookmarkWaitForTheSameRefresh() async throws {
	let gate = AsyncStream<Void>.makeStream()
	let ready = AsyncStream<Void>.makeStream()
	let written = Mutex(false)
	let updated = seriesFixture.replacingOccurrences(
		of: #""seasonNumber":0,"monitored":false"#, with: #""seasonNumber":0,"monitored":true"#)
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let body: String
			if request.httpMethod == "PUT" {
				written.withLock { $0 = true }
				body = "{}"
			} else if url.lastPathComponent == "episode" {
				ready.continuation.finish()
				for await _ in gate.stream { break }
				body = episodeFixture
			} else {
				body = written.withLock { $0 } ? updated : seriesFixture
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		})
	let library = Library(id: UUID(), client: client)
	let details = Details()
	details.metadata = try JSONDecoder().decode(Series.self, from: Data(seriesFixture.utf8))
	let revision = library.monitoringRevision
	let change = MonitorChange.season(0, true)
	let task = Task {
		defer { ready.continuation.finish() }
		return await library.apply(change, to: 7, details: details)
	}
	for await _ in ready.stream { break }
	await details.loadMetadata(7, client: client)
	#expect(library.isMonitoring(7, change))
	#expect(library.monitoringRevision == revision)
	#expect(details.metadata?.seasons?.first?.monitored == false)
	#expect(library.shows == nil)
	gate.continuation.finish()
	#expect(await task.value)
	#expect(!library.isMonitoring(7, change))
	#expect(details.metadata?.seasons?.first?.monitored == true)
	#expect(details.episodes?.count == 2)
	#expect(library.monitoringRevision != revision)
}
