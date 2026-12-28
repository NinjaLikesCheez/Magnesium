import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@Test func seasonPickerKeepsSpecialsAndRecoversFromRemovedSeason() {
	#expect(SeasonSelection.resolve(nil, available: [0, 1, 3]) == 3)
	#expect(SeasonSelection.resolve(0, available: [0, 1, 3]) == 0)
	#expect(SeasonSelection.resolve(3, available: [0, 1]) == 1)
	#expect(SeasonSelection.resolve(nil, available: []) == nil)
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
