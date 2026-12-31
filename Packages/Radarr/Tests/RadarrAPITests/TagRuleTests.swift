import Foundation
import Testing

@testable import RadarrAPI

@Suite struct TagRuleTests {
	@Test func renamePreservesUnknownConditionsAndNestedValues() throws {
		let data = Data(#"""
			{"id":9,"name":"Original","tags":[7],"removeTagsAutomatically":false,"specifications":[
			{"implementation":"Future","name":"Future","required":true,"negate":false,"extra":42,
			"fields":[{"name":"choice","type":"future","value":[null,true,{"precision":1.25}]}]}]}
			"""#.utf8)
		var rule = try JSONDecoder().decode(TagRule.self, from: data)
		rule.name = "Updated"
		let result = try JSONEncoder().encode(rule)
		let before = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
		let after = try #require(JSONSerialization.jsonObject(with: result) as? NSDictionary)
		#expect(after["specifications"] as? NSArray == before["specifications"] as? NSArray)
		#expect(!rule.isValid(available: [8]))
		#expect(rule.isValid(available: [7]))
	}

	@Test func schemaConditionRequiresExistingTag() throws {
		let data = Data(#"""
			{"implementation":"TagSpecification","implementationName":"Tag","fields":[
			{"name":"value","type":"movieTag","value":0}]}
			"""#.utf8)
		let template = try JSONDecoder().decode(TagCondition.self, from: data)
		var rule = TagRule()
		rule.name = "Evenings"
		rule.tags = [7]
		rule.specifications = [template]
		#expect(!rule.isValid(available: [7, 8]))
		rule.specifications[0].fields[0].integer = 8
		#expect(rule.isValid(available: [7, 8]))
		#expect(!rule.isValid(available: [7]))
	}
}
