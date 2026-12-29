import NeuRelease
import Testing

@Suite
struct ReleaseParserTests {
	@Test
	func parsesWithBundledModel() throws {
		let parser = try ReleaseParser()
		let episode = try parser.parse("Lunar.Harbor.S02E03.1080p.WEB-DL.H264-EXAMPLE")
		let movie = try parser.parse("Silent.Orbit.2024.2160p.BluRay.x265-EXAMPLE.mkv")

		#expect(!episode.isDegraded)
		#expect(episode.title == "Lunar Harbor")
		#expect(episode.season == 2)
		#expect(episode.episode == 3)
		#expect(episode.resolution == "1080p")
		#expect(episode.source == "WEB-DL")
		#expect(episode.year == nil)
		#expect(!movie.isDegraded)
		#expect(movie.title == "Silent Orbit")
		#expect(movie.year == 2024)
		#expect(movie.season == nil)
		#expect(movie.episode == nil)
	}

	@Test
	func preservesExplicitZeroes() throws {
		let parser = try ReleaseParser()
		let special = try parser.parse("Show.S00E01.Special.1080p.WEB-DL.x264-GRP.mkv")
		let pilot = try parser.parse("Lunar.Harbor.S01E00.1080p.WEB-DL.H264-EXAMPLE")
		#expect(special.season == 0)
		#expect(pilot.episode == 0)
	}

	@Test(arguments: ["", "Truncated\0Name"])
	func rejectsInvalidNames(_ name: String) throws {
		let parser = try ReleaseParser()
		#expect(throws: ReleaseParser.ParseError.invalidName) {
			try parser.parse(name)
		}
	}
}
