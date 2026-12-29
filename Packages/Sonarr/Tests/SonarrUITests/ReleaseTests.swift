import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@Test func releasesPreserveOrderAndKeepIdenticalGUIDsAcrossIndexers() throws {
	let json = """
		[{"guid":"one","indexerId":3,"title":"Sky","rejected":true,"infoUrl":"https://example.invalid/?apikey=x"},
		{"guid":"one","indexerId":2,"title":"Sea","seeders":5}]
		"""
	let rows = try JSONDecoder().decode([Release].self, from: Data(json.utf8))
	var options = ReleaseOptions()
	#expect(options.visible(rows, text: "").map(\.id) == ["3:one", "2:one"])
	#expect(rows.first?.info == nil)
	options.hideRejected = true
	#expect(options.visible(rows, text: "Sea").map(\.id) == ["2:one"])
}

@Test func releaseSearchUsesOnlyScopedIDs() async throws {
	_ = try await checkingQuery([:]).releases(.rss)
	_ = try await checkingQuery(["seriesId": "7", "seasonNumber": "0"]).releases(.season(7, 0))
	_ = try await checkingQuery(["episodeId": "2"]).releases(.episode(7, 2))
}
