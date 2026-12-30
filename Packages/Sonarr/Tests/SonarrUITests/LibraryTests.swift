import Foundation
import SonarrAPI
import Synchronization
import Testing

@testable import SonarrUI

private func mock(_ reply: @escaping @Sendable () async throws -> String) throws -> Client {
	try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			return (
				Data(try await reply().utf8),
				try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
}
private let sample = #"[{"id":1,"title":"Test","monitored":true}]"#
@MainActor @Test func refreshPreservesSnapshotThenClearsSelection() async throws {
	let attempts = Mutex(0)
	let client = try mock {
		let attempt = attempts.withLock {
			$0 += 1; return $0
		}
		if attempt == 2 { throw Failure.offline }
		return attempt == 1 ? sample : "[]"
	}
	let model = Library(id: UUID(), client: client)
	await model.refresh()
	model.selected = 1
	await model.refresh()
	#expect(model.shows?.count == 1 && model.problem != nil)
	await model.refresh()
	#expect(model.selected == nil && model.problem == nil)
}
@MainActor @Test func stoppedRequestCannotPublish() async throws {
	let (stream, gate) = AsyncStream<Void>.makeStream()
	let (started, signal) = AsyncStream<Void>.makeStream()
	let client = try mock {
		signal.finish()
		for await _ in stream {}
		return sample
	}
	let model = Library(id: UUID(), client: client)
	let task = Task { await model.refresh() }
	for await _ in started {}
	model.stop()
	gate.finish()
	await task.value
	#expect(model.shows == nil)
}
@Test func coverIsolation() async throws {
	let first = Covers()
	let second = Covers()
	let left = try await first.data(1, client: mock { "A" })
	let right = try await second.data(1, client: mock { "B" })
	#expect(left != right)
}
@Test func speculativePosterRequestsAreBounded() async throws {
	let calls = Mutex(0)
	let client = try mock {
		calls.withLock { $0 += 1 }
		return "not an image"
	}
	await Covers().preload(Array(1...5000), client: client)
	#expect(calls.withLock { $0 } == 6)
}

@Test func largeLibrary() throws {
	let data = (1...5000).reversed().map { id in
		"""
		{"id":\(id),"title":"Duplicate","monitored":true,"alternateTitles":[{"title":"Another"}],
		"statistics":{"episodeCount":0,"episodeFileCount":0}}
		"""
	}.joined(separator: ",")
	let shows = try JSONDecoder().decode([Series].self, from: Data("[\(data)]".utf8))
	#expect(shows.first?.statistics?.fraction == nil)
	let rows = Choices(order: .airing).visible(shows, search: "another")
	#expect(rows.count == 5000 && rows.first?.id == 1)
	#expect(Choices(filter: .missing).visible(shows, search: "").isEmpty)
}
