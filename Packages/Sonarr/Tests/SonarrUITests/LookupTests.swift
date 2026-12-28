import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@MainActor @Test func newestLookupWinsAndMatchesOnlyTVDB() async throws {
	let (started, signal) = AsyncStream<Void>.makeStream()
	let (wait, gate) = AsyncStream<Void>.makeStream()
	let client = try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			#expect(request.httpMethod == "GET")
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/series/lookup")
			let old = url.query == "term=Old"
			if old { signal.finish(); for await _ in wait {} }
			let json =
				old
				? #"[{"title":"Old","tvdbId":1}]"#
				: #"[{"title":"Sky","tvdbId":2,"folder":"Sky"},{"title":"Sky","tvdbId":3,"remotePoster":"http://example.invalid"}]"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(json.utf8), response)
		})
	let model = Lookup()
	model.term = "Old"
	let task = Task { await model.search(client, delay: .zero) }
	for await _ in started {}
	model.term = "tvdb:2"
	await model.search(client, delay: .zero)
	gate.finish()
	await task.value
	let raw = #"[{"id":7,"title":"Sky","monitored":true,"tvdbId":3}]"#
	let shows = try JSONDecoder().decode([Series].self, from: Data(raw.utf8))
	#expect(model.rows.map(\.id) == [2, 3])
	#expect(model.rows.compactMap { $0.installed(in: shows)?.id } == [7])
	#expect(model.rows.first?.record.folder == "Sky")
	#expect(model.rows.last?.record.poster == nil)
}

@MainActor @Test func submittingUnchangedTextWaitsForSonarr() async throws {
	let (started, signal) = AsyncStream<Void>.makeStream()
	let (wait, gate) = AsyncStream<Void>.makeStream()
	let client = try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			signal.finish()
			for await _ in wait {}
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data("[]".utf8), response)
		})
	let model = Lookup()
	model.term = "Sky"
	#expect(model.busy)
	let task = Task { await model.search(client, delay: .zero) }
	for await _ in started {}
	model.term = "Sky"
	#expect(model.busy)
	gate.finish()
	await task.value
	#expect(!model.busy)
	#expect(model.rows.isEmpty)
	#expect(model.message == nil)
}
