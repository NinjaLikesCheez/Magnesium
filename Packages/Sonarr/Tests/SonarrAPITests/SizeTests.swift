import Foundation
import SonarrAPI
import Testing

@Test func fractionalRangesAndUnlimited() throws {
	let json = """
		[{"id":4,"title":"HD","quality":{"id":12},"weight":1,"minSize":1.25,"preferredSize":2.375},
		{"id":5,"title":"SD","weight":2}]
		"""
	let limits = try JSONDecoder().decode(SizeBounds.self, from: Data(#"{"min":0,"max":1000}"#.utf8))
	let catalog = try QualityCatalog(data: Data(json.utf8), bounds: limits)
	var row = try #require(catalog.rows.first)
	#expect(row.estimate(minutes: 30) == 71.25)
	#expect(row.estimate(minutes: 60) == 142.5)
	let body = try catalog.payload([row])
	let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
	#expect(fields["preferredSize"] as? Double == 2.375)
	#expect(fields["maxSize"] == nil)
	#expect((fields["quality"] as? [String: Int])?["id"] == 12)
	let batch = try catalog.payload(catalog.rows)
	#expect(try JSONDecoder().decode([QualityRange].self, from: batch) == catalog.rows)
	row.maxSize = 1.5
	#expect(throws: Failure.invalidResponse) { try catalog.payload([row]) }
}
