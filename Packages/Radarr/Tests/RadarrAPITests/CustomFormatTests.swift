import Foundation
import Testing

@testable import RadarrAPI

@Suite struct CustomFormatTests {
	let document = #"""
		{"id":91,"name":"Wide","includeCustomFormatWhenRenaming":false,"future":[null,1.25],
		"specifications":[{"name":"Title","implementation":"Title","required":false,"negate":true,
		"extra":{"deep":[false]},"fields":[{"name":"value","value":"wide","future":[1,null]}]}]}
		"""#

	@Test(arguments: [
		#""future":{"deep":[1]},"#,
		#""selectOptions":[{"value":1,"future":{"nested":true}}],"#,
		#""label":{"future":1},"#,
	])
	func refusesLossyFieldData(_ metadata: String) throws {
		let source = #"""
			{"name":"Wide","includeCustomFormatWhenRenaming":false,"specifications":[
			{"name":"Title","implementation":"Title","required":false,"negate":true,
			"fields":[{\#(metadata)"name":"value","value":"wide"}]}]}
			"""#
		let draft = try CustomFormat.importing(source)
		let catalog = FormatCatalog(rows: [], schema: draft.specifications, profiles: [])
		#expect(!catalog.allows(.save(draft)))
	}

	@Test func nestedCompactValueIsNotWritable() throws {
		let source = #"""
			{"name":"Wide","includeCustomFormatWhenRenaming":false,"specifications":[
			{"name":"Title","implementation":"Title","required":false,"negate":true,
			"fields":{"value":{"future":[null,1]}}}]}
			"""#
		let draft = try CustomFormat.importing(source)
		let catalog = FormatCatalog(rows: [], schema: draft.specifications, profiles: [])
		#expect(!catalog.allows(.save(draft)))
		#expect(try draft.exported().contains("future"))
	}

	@Test func portableRoundTrip() throws {
		var draft = try CustomFormat.importing(document)
		#expect(draft.id == 0)
		draft.specifications[0].required = true
		let result = try JSONDecoder().decode(FilterValue.self, from: Data(draft.exported().utf8))
		let expected = document.replacingOccurrences(of: "\"id\":91,", with: "")
			.replacingOccurrences(of: "\"required\":false", with: "\"required\":true")
		let original = try JSONDecoder().decode(FilterValue.self, from: Data(expected.utf8))
		#expect(result == original)
	}

	@Test(arguments: ["{", "[]", "{}", #"{"name":"X","specifications":[42]}"#])
	func invalidImport(_ text: String) {
		#expect(throws: RadarrError.validation) { try CustomFormat.importing(text) }
	}
}
