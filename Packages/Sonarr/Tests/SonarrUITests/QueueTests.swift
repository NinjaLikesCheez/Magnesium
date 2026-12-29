import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@Test func tabsKeepOneVisibleAndPersistOrder() throws {
	var layout = TabLayout()
	layout.order.reverse()
	for tab in SonarrTab.allCases.dropFirst() { layout.toggle(tab) }
	layout.toggle(.series)
	#expect(layout.visible == [.series])
	#expect(TabLayout.read(try JSONEncoder().encode(layout)).order == layout.order)
	#expect(TabLayout.key(UUID()) != TabLayout.key(UUID()))
}

@Test func queueKeepsPackRowsAndUnknownSizes() throws {
	let raw =
		#"[{"id":1,"downloadId":"p","size":0},{"id":2,"downloadId":"p","size":100,"sizeleft":45},{"id":3,"status":"delay"}]"#
	let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(raw.utf8))
	#expect(rows.map(\.id) == [1, 2, 3])
	#expect(rows[0].progress == nil)
	#expect(rows[1].progress == 0.55)
	#expect(rows[2].timeleft == nil)
	#expect(rows[2].state == "Delayed")
}

@Test func queueArtworkAndEpisodeTitlesUseSeriesIdentity() throws {
	let raw = """
		[{"id":18,"seriesId":42,"series":{"id":42,"title":"Sky","monitored":true},
		"episode":{"id":9,"seasonNumber":1,"episodeNumber":2,"hasFile":false,"monitored":true,"title":"North"}},
		{"id":22,"seriesId":0,"title":"Unknown pack"}]
		"""
	let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(raw.utf8))
	#expect(rows[0].artworkID == 42)
	#expect(rows[0].heading == "Sky")
	#expect(rows[0].context == "S1E2 · North")
	#expect(rows[1].artworkID == nil)
	#expect(rows[1].heading == "Unknown pack")
}

@Test func resetWantedFiltersPreservesCutoffTab() {
	var query = WantedQuery()
	query.cutoff = true
	query.monitored = false
	query.ascending = true
	#expect(query.resetFilters.cutoff)
	#expect(query.resetFilters.monitored)
	#expect(!query.resetFilters.ascending)
}
