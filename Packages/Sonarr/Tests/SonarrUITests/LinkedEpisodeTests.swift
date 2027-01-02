import Common
import Foundation
import MagnesiumModule
import SonarrAPI
import Testing

@testable import SonarrUI

@Suite @MainActor struct LinkedEpisodeTests {
	@Test func routesEpisodesOnly() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let host = IntegrationStore(catalog: [.sonarr(store: InMemoryKeychain())], defaults: defaults)
		let target = try #require(host.add("sonarr"))
		#expect(target.mediaDestination(for: .movie(tmdb: 42)) == nil)
		#expect(target.mediaDestination(for: .episode(seriesTVDB: 42, season: 0, episode: 2)) != nil)
	}

	@Test func rejectsInvalidCoordinatesAndOtherMedia() {
		#expect(EpisodeLookup(.movie(tmdb: 42)) == nil)
		#expect(EpisodeLookup(.episode(seriesTVDB: 0, season: 1, episode: 1)) == nil)
		#expect(EpisodeLookup(.episode(seriesTVDB: 42, season: -1, episode: 1)) == nil)
		#expect(EpisodeLookup(.episode(seriesTVDB: 42, season: 1, episode: 0)) == nil)
	}

	@Test func matchesOnlyTVDBAndCanonicalEpisodeNumbers() async throws {
		let client = try Client(
			address: "https://example.invalid", key: { UUID().uuidString },
			transport: { request in
				let url = try #require(request.url)
				#expect(request.httpMethod == "GET")
				let body: String
				if url.lastPathComponent == "series" {
					body = """
						[{"id":42,"title":"Harbor","tvdbId":4,"monitored":true},
						 {"id":5,"title":"Harbor","tvdbId":42,"monitored":true},
						 {"id":6,"title":"Port","tvdbId":42,"monitored":false}]
						"""
				} else {
					#expect(url.lastPathComponent == "episode")
					let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
					let series = try #require(items?.first { $0.name == "seriesId" }?.value)
					#expect(series == "5" || series == "6")
					body = """
						[{"id":\(series)1,"seasonNumber":0,"episodeNumber":2,"monitored":true,"hasFile":false},
						 {"id":\(series)2,"seasonNumber":1,"episodeNumber":2,"monitored":true,"hasFile":false},
						 {"id":\(series)3,"seasonNumber":0,"episodeNumber":3,"sceneEpisodeNumber":2,
						  "monitored":true,"hasFile":true}]
						"""
				}
				let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
				return (Data(body.utf8), response)
			})
		let lookup = try #require(EpisodeLookup(.episode(seriesTVDB: 42, season: 0, episode: 2)))
		let matches = try await lookup.matches(client: client)
		#expect(matches.map(\.episode.id) == [51, 61])
		#expect(matches.first?.makeDetails().episodes?.map(\.id) == [51, 52, 53])
		let absent = try #require(EpisodeLookup(.episode(seriesTVDB: 42, season: 0, episode: 4)))
		let missing = try await absent.matches(client: client)
		#expect(missing.isEmpty)
	}
}
