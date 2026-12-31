import Foundation
import Testing

@testable import RadarrAPI

@Suite struct ReleasePolicyTests {
	private func decode(_ source: String) throws -> ReleasePolicy {
		try JSONDecoder().decode(ReleasePolicy.self, from: Data(source.utf8))
	}

	private let profile = #"""
		{"id":7,"name":"Example","upgradeAllowed":true,"cutoff":1000,"language":{"id":-2,"name":"Original"},
		"minFormatScore":-20,"cutoffFormatScore":0,"minUpgradeFormatScore":1,"future":null,
		"formatItems":[{"format":3,"name":"Style","score":-10,"next":true}],"items":[
		{"id":1000,"name":"Grouped","allowed":true,"items":[
		{"quality":{"id":2,"name":"Two"},"allowed":true,"items":[],"metadata":[1]},
		{"quality":{"id":3,"name":"Three"},"allowed":true,"items":[]}]},
		{"quality":{"id":0,"name":"Unknown"},"allowed":false,"items":[]}]}
		"""#

	@Test func duplicatePreservesNestedFieldsAndScores() throws {
		let original = try decode(profile)
		var copy = original.duplicate()
		copy.items.swapAt(0, 1)
		copy.formats[0][int: "score"] = -15
		let value = try JSONDecoder().decode(ReleasePolicy.self, from: JSONEncoder().encode(copy))
		#expect(value.fields["id"] == nil)
		#expect(value.fields["future"] == .null)
		#expect(value.items[1] == original.items[0])
		#expect(value.formats[0].fields["next"] == .flag(true))
		#expect(value.languageID == -2)
		#expect(value.qualityIssue(schema: original, languages: [-2]) == nil)
		copy.items[1].setAllowed(false)
		#expect(copy.items[1].items.allSatisfy { !$0[flag: "allowed"] })
		#expect(copy.qualityIssue(schema: original, languages: [-2]) != nil)
	}

	@Test func regroupKeepsEveryLeafAndMapsCutoff() throws {
		var draft = try decode(profile)
		let members = draft.items[0].items
		draft.split(at: 0)
		#expect(draft.items.map(\.qualityID) == [2, 3, 0])
		#expect(draft[int: "cutoff"] == 3)
		draft.groupWithNext(at: 0)
		#expect(draft.items[0].items == members)
		#expect(draft[int: "cutoff"] == draft.items[0].id)
		draft.items[0].fields["future"] = .integer(1)
		let untouched = draft
		draft.split(at: 0)
		#expect(draft == untouched)
	}

	@Test func removedFormatAndImpossibleScores() throws {
		let original = try decode(profile)
		var schema = original
		schema.formats = []
		#expect(original.qualityIssue(schema: schema, languages: [-2]) != nil)
		for key in ["minFormatScore", "cutoffFormatScore", "minUpgradeFormatScore"] {
			var changed = original
			changed[int: key] = key == "minUpgradeFormatScore" ? 0 : (key == "minFormatScore" ? 30 : -30)
			#expect(changed.qualityIssue(schema: original, languages: [-2]) != nil)
		}
	}

	@Test func termsKeepCommasAndGlobalScope() throws {
		var row = try decode(#"{"id":2,"enabled":true,"indexerId":0,"tags":[],"required":["/a{1,2}/i"],"ignored":[]}"#)
		#expect(row.termsIssue(indexers: []) == nil)
		row[terms: "ignored"] = ["/a{1,2}/i"]
		#expect(row.termsIssue(indexers: []) != nil)
		row[terms: "ignored"] = ["/[/i"]
		#expect(row.termsIssue(indexers: []) != nil)
		row[terms: "ignored"] = []
		row[int: "indexerId"] = 8
		#expect(row.termsIssue(indexers: []) != nil)
		#expect(row.termsIssue(indexers: [8]) == nil)
	}

	@Test func zeroDelaysAndProtectedFallback() {
		var row = ReleasePolicy.newDelay
		row.fields["id"] = .integer(1)
		#expect(row.delayIssue(others: []) == nil)
		row.tags = [5]
		#expect(row.delayIssue(others: []) != nil)
		row.fields["id"] = .integer(2)
		#expect(row.delayIssue(others: []) == nil)
		row[int: "torrentDelay"] = -1
		#expect(row.delayIssue(others: []) != nil)
	}
}
