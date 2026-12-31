import Foundation
import RadarrAPI
import Testing

@Suite struct MovieArtworkRevisionTests {
	@Test func lastWritePreservesSingleTickChangesPerCover() throws {
		let before = try movie(poster: "lastWrite=638900000000000000", fanart: "lastWrite=638900000000000001")
		let after = try movie(poster: "lastWrite=638900000000000001", fanart: "lastWrite=638900000000000001")
		#expect(before.posterRevision == "638900000000000000")
		#expect(before.fanartRevision == "638900000000000001")
		#expect(after.posterRevision != before.posterRevision)
		#expect(after.fanartRevision == before.fanartRevision)
	}

	@Test func acceptsDateTimeTickBounds() throws {
		let summary = try movie(poster: "lastWrite=0", fanart: "lastWrite=3155378975999999999")
		#expect(summary.posterRevision == "0")
		#expect(summary.fanartRevision == "3155378975999999999")
	}

	@Test func preservesTwentyCharacterHashesVerbatim() throws {
		let summary = try movie(poster: "h=0123456789aBcDeF0123", fanart: "h=12345678901234567890")
		#expect(summary.posterRevision == "0123456789aBcDeF0123")
		#expect(summary.fanartRevision == "12345678901234567890")
	}

	@Test(arguments: [
		"lastWrite=", "lastWrite=-1", "lastWrite=+1", "lastWrite=01", "lastWrite=1.0", "lastWrite=１２",
		"lastWrite=3155378976000000000", "lastWrite=12345678901234567890", "lastWrite=%31", "lastwrite=1",
		"lastWrite=1&lastWrite=2", "lastWrite=1&apikey=fixture", "apikey=fixture&lastWrite=1",
		"lastWrite=1%26apikey%3Dfixture", "h=0123456789abcdef0123&lastWrite=1", "lastWrite=1&h=0123456789abcdef0123",
		"h=0123456789abcdef0123&apikey=fixture", "h=0123456789abcdef012", "h=0123456789abcdef012g",
	])
	func rejectsMalformedOrAdditionalQueryItems(_ query: String) throws {
		let summary = try movie(poster: query, fanart: query)
		#expect(summary.posterRevision == nil)
		#expect(summary.fanartRevision == nil)
	}

	private func movie(poster: String, fanart: String) throws -> MovieSummary {
		let body = """
			{"id":9,"images":[
			  {"coverType":"poster","url":"/MediaCover/9/poster.jpg?\(poster)"},
			  {"coverType":"fanart","url":"/MediaCover/9/fanart.jpg?\(fanart)"}
			]}
			"""
		return try JSONDecoder().decode(MovieSummary.self, from: Data(body.utf8))
	}
}
