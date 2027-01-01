import Foundation
import TautulliAPI
import Testing

@testable import TautulliUI

@Suite @MainActor struct ReportsViewTests {
	@Test(arguments: ["=1", "+2", "-3", "@sum", "\t=4", " \r\n+5", "＝6"])
	func neutralizesFormulaPrefixes(prefix: String) {
		let cell = ReportsView.Model.cell(prefix + ",\"test\"")
		#expect(cell.hasPrefix("\"'"))
		#expect(cell.hasSuffix(",\"\"test\"\"\""))
		#expect(!cell.contains("\n"))
	}

	@Test func localReportFiltersAndOmitsViewer() throws {
		let data = Data(
			"""
			[{"row_id":1,"title":"=1","friendly_name":"Viewer","percent_complete":90},
			 {"row_id":2,"title":"Other","percent_complete":20}]
			""".utf8)
		let rows = try JSONDecoder().decode([Play].self, from: data)
		let csv = ReportsView.Model.csv(rows, minimum: 80)
		#expect(String(data: csv, encoding: .utf8) == "Title,Percent complete\r\n\"'=1\",90\r\n")
	}

	@Test(arguments: [true, false])
	func shareCompletionAndCancellationRemoveOnlyOwnedFile(completed: Bool) throws {
		let file = try ReportFile(data: Data("Sample".utf8), metadata: false)
		let other = try ReportFile(data: Data("Other".utf8), metadata: true)
		defer { other.remove() }
		#expect(FileManager.default.fileExists(atPath: file.url.path))
		file.finish(completed: completed)
		#expect(!FileManager.default.fileExists(atPath: file.url.path))
		#expect(FileManager.default.fileExists(atPath: other.url.path))
	}
}
