import Foundation
import SonarrAPI
import Testing

@Test func statsUseAggregateNotTagSums() throws {
	let json = """
		{"seriesCount":1,"seasonCount":0,"completedSeasonCount":0,"totalEpisodeCount":2,
		"monitoredEpisodeCount":2,"downloadedEpisodeCount":2,"missingEpisodeCount":0,"unairedEpisodeCount":0,
		"episodeFileCount":1,"sizeOnDisk":0,"qualityStatistics":[],
		"qualityProfileStatistics":[{"qualityProfileId":9,"episodeFileCount":1,"sizeOnDisk":0}],
		"tagStatistics":[{"tagId":1,"episodeFileCount":1,"sizeOnDisk":0},{"tagId":2,"episodeFileCount":1,"sizeOnDisk":0}]}
		"""
	let stats = try JSONDecoder().decode(LibraryStats.self, from: Data(json.utf8))
	#expect(stats.completion == nil)
	#expect(stats.downloadedEpisodeCount == 2 && stats.episodeFileCount == 1)
	#expect(stats.tagStatistics.count == 2)
	#expect(stats.qualityProfileStatistics.first?.title == "Unavailable #9")
}
@Test func stableNeverRequestsStatistics() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/system/status")
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(#"{"appName":"Sonarr","version":"4.0.20.3014"}"#.utf8), response)
		})
	await #expect(throws: Failure.unsupported) { try await client.statistics(StatsFilter()) }
}
