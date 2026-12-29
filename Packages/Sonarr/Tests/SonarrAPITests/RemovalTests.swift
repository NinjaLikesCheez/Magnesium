import Foundation
import SonarrAPI
import Testing

@Test(arguments: [true, false], [true, false]) func independentRemovalOptions(files: Bool, exclude: Bool) throws {
	var request = Removal()
	request.files = files; request.exclude = exclude
	for ids: Set<Int> in [[1], [1, 2]] {
		let data = try JSONEncoder().encode(request.payload(ids))
		let value = try JSONDecoder().decode(Wire.self, from: data)
		#expect(value["deleteFiles"] == .flag(files))
		#expect(value["addImportListExclusion"] == .flag(exclude))
		#expect(value["seriesIds"].items.count == ids.count)
	}
}
