import Foundation
import SonarrAPI
import Testing

@Test func searchTargetsDoNotWidenToWholeLibrary() throws {
	func payload(_ command: SearchCommand) throws -> [String: Any] {
		try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
	}
	let selected = try payload(.episodes([31, 2, 31]))
	#expect(selected["episodeIds"] as? [Int] == [2, 31])
	#expect(selected["name"] as? String == "EpisodeSearch")
	let season = try payload(.series(3, season: 0))
	#expect(season["seasonNumber"] as? Int == 0)
	#expect(season["seriesId"] as? Int == 3)
	#expect(season["name"] as? String == "SeasonSearch")
	let whole = try payload(.wanted(cutoff: false, monitored: true))
	#expect(whole["episodeIds"] == nil)
	#expect(whole["seriesId"] == nil)
	#expect(whole["name"] as? String == "MissingEpisodeSearch")
	let narrowed = try payload(.wanted(cutoff: true, monitored: false, series: 7))
	#expect(narrowed["seriesId"] as? Int == 7)
	#expect(narrowed["monitored"] as? Bool == false)
	#expect(narrowed["name"] as? String == "CutoffUnmetEpisodeSearch")
}
