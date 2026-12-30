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

@Test func downloadHeaderShowsQualityOnceWithoutEpisodeMetadata() throws {
	let raw = #"{"id":1,"seriesId":42,"quality":{"quality":{"name":"HD"}},"downloadClient":"Client"}"#
	let row = try JSONDecoder().decode(QueueEntry.self, from: Data(raw.utf8))
	#expect(row.downloadFacts == ["HD", "Client"])
}

@Test func downloadSummaryHandlesIncompleteAndInconsistentTransfers() throws {
	let raw = """
		[{"id":1,"size":100,"sizeleft":45},{"id":2,"size":100},{"id":3,"size":0,"sizeleft":0},
		{"id":4,"size":100,"sizeleft":120},{"id":5,"size":100,"sizeleft":-1}]
		"""
	let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(raw.utf8))
	#expect(rows.map(\.downloadedBytes) == [55, nil, nil, 0, 100])
	#expect(rows.map(\.downloadSize) == [100, 100, nil, 100, 100])
}

@Test func sonarrActivityKeepsEpisodeContextIndependentOfTransferProgress() throws {
	let raw = """
		[{"id":9,"seriesId":42,"seasonNumber":0,"size":100,"sizeleft":100},
		 {"id":10,"seriesId":42,"seasonNumber":2,"sizeleft":0,"trackedDownloadState":"importBlocked"}]
		"""
	let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(raw.utf8))
	#expect(rows.map(\.artworkID) == [42, 42])
	#expect(rows.map(\.context) == ["Specials", "Season 2"])
	#expect(rows.map(\.downloadedBytes) == [0, nil])
	#expect(rows.last?.downloadMessages == ["Sonarr couldn’t import this download."])
}

@Test func downloadAttentionIncludesSilentFailuresButNotEmptyNotices() throws {
	let raw = """
		[{"id":1,"status":"failed"},{"id":2,"trackedDownloadStatus":"error"},
		{"id":3,"statusMessages":[{"messages":["Check folder"]}]},
		{"id":4,"errorMessage":"","statusMessages":[{}]},{"id":5,"trackedDownloadStatus":"warning"}]
		"""
	let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(raw.utf8))
	#expect(rows.map(\.needsAttention) == [true, true, true, false, true])
}

@Test func blockedDownloadsExplainTheProblemWithoutServerMessages() throws {
	let raw = """
		[{"id":1,"status":"downloadClientUnavailable"},{"id":2,"trackedDownloadState":"importBlocked"},
		{"id":3,"trackedDownloadState":"failedPending"},{"id":4,"trackedDownloadState":"failed"}]
		"""
	let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(raw.utf8))
	#expect(rows.allSatisfy { $0.needsAttention })
	#expect(rows.allSatisfy { !$0.downloadMessages.isEmpty })
}

@Test func unmatchedDownloadDoesNotRepeatItsHeading() throws {
	let row = try JSONDecoder().decode(QueueEntry.self, from: Data(#"{"id":1,"status":"delay"}"#.utf8))
	#expect(row.heading == "Unmatched release")
	#expect(row.downloadFacts.isEmpty)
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
