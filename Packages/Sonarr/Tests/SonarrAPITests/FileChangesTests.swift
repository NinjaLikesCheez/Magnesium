import Foundation
import SonarrAPI
import Testing

@Test func fileLanguagesDoNotWriteQuality() throws {
	let files: [Wire] = [1, 2].map { .map(["id": .int($0), "seriesId": .int(5), "quality": .map([:])]) }
	var changes = FileChanges()
	changes.updates["languages"] = .list([.map(["id": .int(2)])])
	let data = try changes.data(files, series: 5, delete: false)
	let values = try JSONDecoder().decode([Wire].self, from: data)
	#expect(values.count == 2)
	#expect(values.allSatisfy { $0["quality"] == .null })
	#expect(throws: ConfigError.self) { try changes.data(files, series: 6, delete: true) }
}
