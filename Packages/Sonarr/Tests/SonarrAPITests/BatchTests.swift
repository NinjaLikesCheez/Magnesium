import SonarrAPI
import Testing

@Test func batchUsesOnlySelectedTags() throws {
	var edit = BatchEdit()
	edit.fields["applyTags"] = "add"; edit.tags = [3]
	let value = try edit.payload([9, 2])
	#expect(
		value == .map(["seriesIds": .list([.int(2), .int(9)]), "applyTags": .text("add"), "tags": .list([.int(3)])]))
	edit.fields["preset"] = "future"
	#expect(try edit.payload([2])["tags"] == .null)
}
