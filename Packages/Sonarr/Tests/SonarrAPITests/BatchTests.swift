import Foundation
import SonarrAPI
import Testing

@Test func batchUsesOnlySelectedTags() throws {
	var edit = BatchEdit()
	edit.fields["applyTags"] = "add"; edit.tags = [3]
	guard case .editor(let editor) = try edit.payload([9, 2]) else {
		Issue.record("Expected a series edit")
		return
	}
	let value = try JSONDecoder().decode(Wire.self, from: JSONEncoder().encode(editor))
	#expect(
		value == .map(["seriesIds": .list([.int(2), .int(9)]), "applyTags": .text("add"), "tags": .list([.int(3)])]))
	edit.fields["preset"] = "future"
	guard case .seasonPass(let pass) = try edit.payload([2]) else {
		Issue.record("Expected a season pass")
		return
	}
	let preset = try JSONDecoder().decode(Wire.self, from: JSONEncoder().encode(pass))
	#expect(preset["tags"] == .null)
	#expect(preset["monitoringOptions"]["monitor"] == .text("future"))
}

@Test(arguments: [MonitorPreset.monitorSpecials, .unmonitorSpecials])
func bulkSpecialsPreserveMonitoring(_ preset: MonitorPreset) throws {
	var edit = BatchEdit()
	edit.fields["preset"] = preset.rawValue
	guard case .seasonPass(let pass) = try edit.payload([3, 5]) else {
		Issue.record("Expected a season pass")
		return
	}
	let body = try JSONDecoder().decode(Wire.self, from: JSONEncoder().encode(pass))
	#expect(body["series"].items == [.map(["id": .int(3)]), .map(["id": .int(5)])])
	#expect(body["monitoringOptions"]["monitor"] == .text(preset.rawValue))
}
