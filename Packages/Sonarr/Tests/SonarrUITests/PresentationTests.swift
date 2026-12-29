import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@Test func seasonExpansionSupportsMultipleSeasonsAndSpecials() {
	var state = SeasonExpansion()
	let numbers = [3, 1, 0]
	#expect(state.open.isEmpty)
	state.toggle(0)
	state.toggle(3)
	#expect(state.open == [0, 3])
	state.toggle(3)
	#expect(state.open == [0])
	state.toggleAll(numbers)
	#expect(state.allOpen(numbers))
	#expect(!state.allOpen([4, 3, 1, 0]))
	state.toggleAll(numbers)
	#expect(state.open.isEmpty)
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
