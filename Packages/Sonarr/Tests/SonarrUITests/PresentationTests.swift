import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@Test func grabbedDetailsSeparateReleaseFactsFromPrivateAndEmptyFields() throws {
	let raw = """
		{"id":1,"seriesId":7,"episodeId":9,"eventType":"grabbed","date":"2026-03-05T12:00:00Z",
		"sourceTitle":"magnet:example","languages":[],"customFormatScore":0,
		"data":{"indexer":"Example","downloadUrl":"private","note":"  ","releaseGroup":"Group"}}
		"""
	let event = try JSONDecoder().decode(HistoryEvent.self, from: Data(raw.utf8))
	let info = HistoryDetailInfo(event: event)
	#expect(info.source == "Hidden for privacy")
	#expect(info.release.map(\.value) == ["0"])
	#expect(info.details.map(\.label) == ["Indexer", "Release group"])
	#expect(info.details.map(\.value) == ["Example", "Group"])
}

@Test func seasonGroupsKeepSpecialsEmptySeasonsAndEpisodeOnlyRows() throws {
	let raw = """
		{"id":7,"title":"Sky","monitored":true,"seasons":[
		{"seasonNumber":0,"monitored":false},{"seasonNumber":3,"monitored":true},
		{"seasonNumber":2,"monitored":true}]}
		"""
	let show = try JSONDecoder().decode(Series.self, from: Data(raw.utf8))
	let rows = """
		[{"id":1,"seasonNumber":0,"episodeNumber":1,"monitored":false,"hasFile":false},
		{"id":2,"seasonNumber":1,"episodeNumber":1,"monitored":true,"hasFile":true},
		{"id":3,"seasonNumber":2,"episodeNumber":1,"monitored":true,"hasFile":false,"airDateUtc":"2025-03-03T03:00:00Z"},
		{"id":4,"seasonNumber":2,"episodeNumber":2,"monitored":false,"hasFile":true}]
		"""
	let episodes = try JSONDecoder().decode([Episode].self, from: Data(rows.utf8))
	let all = SeasonGroup.groups(show: show, episodes: episodes)
	#expect(all.map(\.id) == [3, 2, 1, 0])
	#expect(all.first?.episodes.isEmpty == true)
	#expect(all.last?.scope.title == "Specials")
	#expect(all.last?.monitored == false)
	#expect(all.first { $0.id == 1 }?.season == nil)
	let selected = SeasonGroup.groups(show: show, episodes: episodes, scope: .season(2))
	#expect(selected.count == 1)
	let second = try #require(selected.first)
	#expect(second.episodes.map(\.id) == [3, 4])
	#expect(second.mixed)
	#expect(second.premiere?.ISO8601Format() == "2025-03-03T03:00:00Z")
	#expect(second.scope.search(show).command == .series(7, season: 2))
	#expect(SeasonScope.season(0).search(show).command == .series(7, season: 0))
	#expect(SeasonScope.all.search(show).command == .series(7))
}

@Test func libraryPreservesSavedListLayoutAndFormatsAiring() throws {
	let decoder = JSONDecoder()
	let settings = Data(#"{"order":"title","filter":"all","posters":false}"#.utf8)
	let existing = try decoder.decode(Choices.self, from: settings)
	#expect(!existing.posters)
	#expect(Choices().posters)
	let raw = """
		{"id":5,"title":"Sky","year":2024,"status":"continuing","monitored":true,
		"nextAiring":"2026-01-03T22:00:00.000Z"}
		"""
	let show = try decoder.decode(Series.self, from: Data(raw.utf8))
	#expect(show.nextDate?.ISO8601Format() == "2026-01-03T22:00:00Z")
	#expect(show.subtitle == "2024 · Continuing")
}

@Test func heroFadeFollowsWrappingTitlesAndStaysInsideArtwork() {
	let compact = HeroFade.fadeStart(height: 296, caption: 50)
	let wrapped = HeroFade.fadeStart(height: 296, caption: 130)
	#expect(wrapped < compact)
	#expect(compact > 0 && compact <= 0.55)
	#expect(HeroFade.fadeStart(height: 0, caption: 500) == 0)
}

@MainActor @Test func seriesArtworkCollapsesAtTheCurrentBarHeightAndReopensOnPull() {
	let artwork = SeriesArtwork()
	artwork.barHeight = 110
	artwork.bottom = 111
	#expect(!artwork.collapsed)
	artwork.bottom = 110
	#expect(artwork.collapsed)
	artwork.barHeight = 64
	#expect(!artwork.collapsed)
	artwork.bottom = 0
	#expect(artwork.collapsed)
	artwork.bottom = 460
	#expect(!artwork.collapsed)
}

@Test func backdropRequestTracksChangesWithinOneSeries() throws {
	let first = try #require(URL(string: "https://example.invalid/first.jpg"))
	let second = try #require(URL(string: "https://example.invalid/second.jpg"))
	let request = BackdropRequest(series: 7, still: first)
	#expect(request != BackdropRequest(series: 7, still: second))
	#expect(request != BackdropRequest(series: 7, still: nil))
	#expect(request != BackdropRequest(series: 8, still: first))
}

@Test func episodeHeaderFallsBackToNumberingWithoutRepeatingIt() throws {
	let raw = #"{"id":1,"seasonNumber":0,"episodeNumber":3,"monitored":true,"hasFile":false,"title":"  "}"#
	let episode = try JSONDecoder().decode(Episode.self, from: Data(raw.utf8))
	let header = EpisodeHeaderInfo(episode: episode, series: "Sky", type: nil)
	#expect(header.title == "S0E3")
	#expect(header.facts == ["Sky"])
	#expect(header.still == nil)
}

@Test func episodeHeaderPreservesDailyNumberingAndSkipsInvalidArtwork() throws {
	let raw = """
		{"id":2,"seasonNumber":1,"episodeNumber":4,"monitored":true,"hasFile":true,"title":"North",
		"airDate":"2026-03-05","images":[{"url":"/local.jpg"},{"remoteUrl":"https://example.invalid/still.jpg"}]}
		"""
	let episode = try JSONDecoder().decode(Episode.self, from: Data(raw.utf8))
	let header = EpisodeHeaderInfo(episode: episode, series: nil, type: "daily")
	#expect(header.title == "North")
	#expect(header.facts == ["S1E4 · 2026-03-05"])
	#expect(header.still?.absoluteString == "https://example.invalid/still.jpg")
}
