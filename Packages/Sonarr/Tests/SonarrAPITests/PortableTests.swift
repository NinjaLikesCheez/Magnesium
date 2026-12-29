import SonarrAPI
import Testing

@Test func portableFormat() throws {
	let spec = Wire.map([
		"implementation": .text("Example"), "name": .text("Name"), "negate": .flag(true), "fields": .list([]),
	])
	let value = Wire.map(["name": .text("Rule"), "id": .int(3), "specifications": .list([spec])])
	let json = try Catalog.portable(value)
	let result = try Catalog.decodeFormat(json, schema: [spec])
	#expect(result["id"] == .null)
	#expect(result["specifications"].items.first?["negate"] == .flag(true))
	#expect(throws: ConfigError.self) { try Catalog.decodeFormat(json, schema: []) }
}
