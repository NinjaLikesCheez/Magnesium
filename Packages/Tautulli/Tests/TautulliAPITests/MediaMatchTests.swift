import Foundation
import Testing

@testable import TautulliAPI

@Suite struct MediaMatchTests {
	@Test func providerScope() throws {
		let decoder = JSONDecoder()
		let movie = try decoder.decode(
			MediaMatch.self, from: Data(#"{"rating_key":9,"media_type":"movie","guids":["tmdb://17"]}"#.utf8))
		#expect(movie.movie == 17)
		let episode = try decoder.decode(
			MediaMatch.self,
			from: Data(
				#"{"rating_key":3,"media_type":"episode","guids":["tvdb://1"],"grandparent_guids":["tvdb://5"]}"#.utf8))
		#expect(episode.series == 5)
		#expect(episode.movie == nil)
		#expect(MediaMatch.provider(["tmdb://17", "tmdb://18"], scheme: "tmdb") == nil)
		#expect(MediaMatch.provider(["tmdb://17?token=bad"], scheme: "tmdb") == nil)
		#expect(movie.plexURL(machine: "a/b") == nil)
		let url = try #require(movie.plexURL(machine: "a9"))
		#expect(url.absoluteString == "https://app.plex.tv/desktop/#!/server/a9/details?key=%2Flibrary%2Fmetadata%2F9")
	}
}
