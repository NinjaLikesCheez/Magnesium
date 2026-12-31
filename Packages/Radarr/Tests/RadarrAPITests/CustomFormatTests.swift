import Foundation
import Testing

@testable import RadarrAPI

@Suite struct CustomFormatTests {
	let document = #"""
		{"id":91,"name":"Wide","includeCustomFormatWhenRenaming":false,"future":[null,1.25],
		"specifications":[{"name":"Title","implementation":"Title","required":false,"negate":true,
		"extra":{"deep":[false]},"fields":[{"name":"value","value":"wide","future":[1,null]}]}]}
		"""#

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
