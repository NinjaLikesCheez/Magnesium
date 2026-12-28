import SonarrAPI
import Testing

@Test func tagReferences() throws {
	#expect(try Catalog.label("  SciFi ") == "scifi")
	let detail = Wire.map(["indexerIds": .list([.int(2), .int(3)]), "seriesIds": .list([.int(5)])])
	#expect(Catalog.usage(detail) == ["indexer: 2, 3", "series: 5"])
}
