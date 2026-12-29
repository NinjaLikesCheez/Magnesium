import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@MainActor @Test func wantedDeduplicatesOverlapsAndResetsSelection() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let cutoff = url.path.hasSuffix("cutoff")
			let second = url.query?.contains("page=2") == true
			let ids = cutoff ? [3] : (second ? [2, 3] : [1, 2])
			let rows: [[String: Any]] = ids.map { id in
				["id": id, "seriesId": 10, "seasonNumber": 1, "episodeNumber": id, "monitored": true, "hasFile": cutoff]
			}
			let body: [String: Any] = [
				"records": rows, "page": second ? 2 : 1, "pageSize": 2, "totalRecords": cutoff ? 1 : 3,
			]
			return (
				try JSONSerialization.data(withJSONObject: body),
				try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let model = Wanted()
	await model.load(client, reset: true)
	model.selection.insert(1)
	await model.load(client, reset: false)
	model.selection.insert(3)
	#expect(model.pages.rows.map(\.id) == [1, 2, 3])
	#expect(model.selection == [1, 3])
	model.query.monitored = false
	#expect(model.selection.isEmpty)
	model.query.cutoff = true
	await model.load(client, reset: true)
	#expect(model.pages.rows.map(\.id) == [3])
	#expect(model.pages.rows.first?.episode.hasFile == true)
}
