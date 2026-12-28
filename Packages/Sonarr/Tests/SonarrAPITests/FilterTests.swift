import Foundation
import SonarrAPI
import Testing

@Test func webRulesHandleMixedTagsAndMissingDates() async throws {
	let json = """
		{"id":5,"type":"series","label":"A","filters":[
		{"key":"tags","type":"notContains","value":[4,9]},
		{"key":"title","type":"contains","value":["sky","orbit"]},
		{"key":"year","type":"greaterThan","value":[2000]}]}
		"""
	var filter = try JSONDecoder().decode(SavedFilter.self, from: Data(json.utf8))
	let raw = """
		[{"id":1,"title":"Sky","year":2001,"monitored":true,"tags":[1,2]},
		{"id":2,"title":"Orbit","year":2005,"monitored":true,"tags":[1,9]}]
		"""
	let shows = try JSONDecoder().decode([Series].self, from: Data(raw.utf8))
	#expect(filter.valid)
	#expect(shows.filter(filter.matches).map(\.id) == [1])
	filter.filters.append(.map(["key": .text("nextAiring"), "type": .text("lessThan"), "value": .text("2026-01-01")]))
	#expect(shows.filter(filter.matches).isEmpty)
	filter.filters.append(.map(["key": .text("futureField"), "value": .text("preserved")]))
	let copy = try JSONDecoder().decode(SavedFilter.self, from: JSONEncoder().encode(filter))
	#expect(copy == filter && !copy.valid)
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { _ in
			Issue.record("Invalid rules reached transport")
			throw Failure.invalidResponse
		})
	await #expect(throws: Failure.invalidResponse) { try await client.storeFilter(copy, original: copy, remove: false) }
}
