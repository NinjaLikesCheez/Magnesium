import SonarrAPI
import Testing

@Test(arguments: [true, false], [true, false]) func independentRemovalOptions(files: Bool, exclude: Bool) {
	var request = Removal()
	request.files = files; request.exclude = exclude
	for ids: Set<Int> in [[1], [1, 2]] {
		let value = request.payload(ids)
		#expect(value["deleteFiles"] == .flag(files))
		#expect(value["addImportListExclusion"] == .flag(exclude))
		#expect(value["seriesIds"].items.count == ids.count)
	}
}
