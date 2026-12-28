import Foundation
import SonarrAPI
import Testing

@Test func unknownHistoryKeepsUsefulDetailsButNotPrivateLinks() throws {
	let json = """
		{"id":5,"seriesId":2,"episodeId":3,"date":"2026-01-01","eventType":"futureEvent",
		"data":{"reason":"quality","infoUrl":"https://example.invalid/a","message":"https://example.invalid/?apikey=x"}}
		"""
	let event = try JSONDecoder().decode(HistoryEvent.self, from: Data(json.utf8))
	#expect(event.label == "futureEvent")
	#expect(event.fields["reason"] == "quality")
	#expect(event.fields["infoUrl"] == nil)
	#expect(event.fields["message"] == "Hidden for privacy")
	#expect(!event.eligible)
}

@Test func historyScopesStaySeparate() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path.hasSuffix("/history/series"))
			#expect(url.query?.contains("seasonNumber=0") == true)
			#expect(url.query?.contains("seriesId=8") == true)
			return (
				Data("[]".utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let page = try await client.history(.series(8, 0), filter: HistoryFilter(), page: 1)
	#expect(page.totalRecords == 0)
}
