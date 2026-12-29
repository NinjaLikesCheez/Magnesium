import Foundation
import SonarrAPI
import Testing

@Suite struct EndpointTests {
	private func client(
		_ reply: String = "", status: Int = 200,
		check: @escaping @Sendable (URLRequest, URL) throws -> Void = { _, _ in }
	) throws -> Client {
		let key = UUID().uuidString
		return try Client(
			address: "https://example.invalid/proxy/tv/", key: { key },
			transport: { request in
				let url = try #require(request.url)
				#expect(url.host == "example.invalid")
				#expect(!url.absoluteString.contains(key))
				#expect(request.value(forHTTPHeaderField: "X-Api-Key") == (url.path.hasSuffix("/ping") ? nil : key))
				try check(request, url)
				let http = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
				return (Data(reply.utf8), http)
			})
	}

	@Test func queueSupportsEveryFilterAndDecodesPagedRecords() async throws {
		let response = """
			{"page":2,"totalRecords":55,"sortDirection":"descending","records":[
			{"id":42,"status":"paused","added":"2026-01-02T03:04:05.1234567Z",
			"estimatedCompletionTime":"2026-01-02T03:05:06Z","series":{"seriesType":"anime"}}]}
			"""
		let api = try client(response) { request, url in
			#expect(request.httpMethod == "GET")
			#expect(request.httpBody == nil)
			#expect(url.path == "/proxy/tv/api/v3/queue")
			let query =
				"page=2&pageSize=10&sortKey=progress&sortDirection=descending&includeUnknownSeriesItems=false"
				+ "&includeSeries=true&includeEpisode=false&seriesIds=1&seriesIds=2&protocol=torrent"
				+ "&languages=5&languages=7&quality=4&quality=3&status=paused&status=downloadClientUnavailable"
			#expect(url.query == query)
		}
		let page = try await api.send(
			.getQueue(
				page: 2, pageSize: 10, sortKey: "progress", sortDirection: .descending,
				includeUnknownSeriesItems: false, includeSeries: true, includeEpisode: false, seriesIds: [1, 2],
				protocol: .torrent, languages: [5, 7], quality: [4, 3], status: [.paused, .downloadClientUnavailable]))
		#expect(page.sortDirection == .descending)
		let entry = try #require(page.records?.first)
		#expect(entry.status == .paused)
		#expect(entry.series?.seriesType == .anime)
		#expect(entry.added != nil && entry.estimatedCompletionTime != nil)
	}

	@Test func optionalFiltersAndSpecialCharacters() async throws {
		let term = "C++ & 100% #1/冬?x=y"
		let api = try client("[]") { _, url in
			let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
			#expect(query == [URLQueryItem(name: "term", value: term)])
			#expect(url.absoluteString.contains("C%2B%2B"))
		}
		_ = try await api.send(.getSeriesLookup(term: term))
		let defaults = try client("[]") { _, url in #expect(url.query == nil) }
		_ = try await defaults.send(.getEpisode(episodeIds: []))
	}

	@Test func seriesEditOmitsReadOnlyAndAbsentProperties() async throws {
		let response = #"{"id":7,"ended":true,"languageProfileId":2,"title":"Sky","added":"1970-01-01T00:00:00Z"}"#
		let api = try client(response) { request, url in
			#expect(url.path == "/proxy/tv/api/v3/series/7")
			guard request.httpMethod == "PUT" else { return }
			#expect(url.query == "moveFiles=false")
			#expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
			let data = try #require(request.httpBody)
			let value = try JSONDecoder().decode(Wire.self, from: data)
			#expect(
				value
					== .map([
						"id": .int(7), "title": .text("Sky"), "monitored": .flag(false),
						"added": .text("1970-01-01T00:00:00.000Z"),
					]))
		}
		var series = try await api.send(.getSeriesById(id: 7))
		#expect(series.ended == true)
		series.monitored = false
		_ = try await api.send(.putSeriesById(id: 7, moveFiles: false), body: series)
	}

	@Test(arguments: ["", ".", "..", "../x", "/x", "a/\u{301}b", "%2e%2e", "x\\y", "x?apiKey=y", "x#y", "a\nb"])
	func rejectsUnsafeSegmentsBeforeTransport(_ value: String) async throws {
		let api = try client { _, _ in Issue.record("Unexpected transport call") }
		await #expect(throws: Failure.path) { try await api.send(.getLogFileByFilename(filename: value)) }
		await #expect(throws: Failure.path) { try await api.send(.postIndexerActionByName(name: value), body: .init()) }
	}

	@Test func checksNumericBoundsBeforeTransport() async throws {
		let api = try client { _, _ in Issue.record("Unexpected transport call") }
		await #expect(throws: Failure.path) { try await api.send(.getSeriesById(id: Int.max)) }
		await #expect(throws: Failure.path) { try await api.send(.getEpisode(episodeIds: [1, Int.min])) }
	}

	@Test func onlyProviderTestAllAcceptsFailedTestReports() async throws {
		let api = try client(#"[{"id":1,"isValid":false}]"#, status: 400)
		let results = try await api.testProviders(.indexer)
		#expect(results.first?.passed == false)
		await #expect(throws: Failure.server(400)) {
			try await api.send(.postIndexerActionByName(name: "testall"), body: .init())
		}
	}

	@Test func headPingAndNoContentAreBodyless() async throws {
		let api = try client(status: 204) { request, url in
			#expect(request.httpMethod == "HEAD")
			#expect(url.path == "/proxy/tv/ping")
			#expect(request.httpBody == nil)
		}
		#expect(try await api.send(.headPing()).isEmpty)
		await #expect(throws: Failure.invalidResponse) { try await client(status: 204).send(.getSeries()) }
	}

	@Test func unknownNamingFieldsStayOutOfURL() async throws {
		let draft = try SettingsDraft(
			section: .naming, resource: Data(#"{"id":1,"renameEpisodes":false,"futureSetting":"unrelated"}"#.utf8))
		let api = try client("{}") { _, url in
			#expect(url.query == "renameEpisodes=false&id=1")
		}
		_ = try await api.namingExamples(draft)
	}
}
