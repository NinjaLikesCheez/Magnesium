import Foundation
import SonarrAPI
import Testing

@Test func copiedRulesPreserveExpressionsWithoutEnablingThem() throws {
	var rule = ReleasePolicy()
	rule.id = 7
	rule.tags = [3]
	rule.indexerId = 2
	rule.required = [#"/\bS\d{1,2}\b/i"#, "a,b"]
	rule.ignored = [#"a\b"#]
	let duplicate = rule.copy
	#expect(duplicate.id == nil && !duplicate.enabled)
	let encoded = try JSONEncoder().encode(duplicate)
	let decoded = try JSONDecoder().decode(ReleasePolicy.self, from: encoded)
	#expect(decoded.required == rule.required && decoded.ignored == rule.ignored)
	#expect(decoded.tags == rule.tags && decoded.indexerId == 2)
	#expect(decoded.valid)
	rule.ignored = ["   "]
	#expect(!rule.valid)
}
