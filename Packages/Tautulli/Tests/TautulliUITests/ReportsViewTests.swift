import Foundation
import Testing
import UIKit

@testable import TautulliAPI
@testable import TautulliUI

@Suite @MainActor struct ReportsViewTests {
	@Test(arguments: ["=1", "+2", "-3", "@sum", "\t=4", " \r\n+5", "＝6"])
	func neutralizesFormulaPrefixes(prefix: String) {
		let cell = ReportsView.Model.cell(prefix + ",\"test\"")
		#expect(cell.hasPrefix("\"'"))
		#expect(cell.hasSuffix(",\"\"test\"\"\""))
		#expect(!cell.contains("\n"))
	}

	@Test(arguments: ["alias", "replacement", "lost"])
	func checksReviewedLibraryAndRetainsLostRequest(_ scenario: String) async throws {
		let row = #"{"section_id":"7","section_name":"Lake","section_type":"movie"}"#
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		var writes = 0
		let client = TautulliClient(connection: connection) { request in
			if request.httpMethod == "POST" {
				writes += 1
				throw URLError(.timedOut)
			}
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let data: String
			switch scenario {
			case "replacement": data = row.replacingOccurrences(of: "Lake", with: "Sea")
			case "alias": data = row + "," + row.replacingOccurrences(of: "7", with: "07")
			default: data = row
			}
			return (Data(#"{"response":{"result":"success","data":[\#(data)]}}"#.utf8), response)
		}
		let operations = ServerOperations()
		for _ in 0..<2 {
			let model = ReportsView.Model(operations: operations)
			model.libraries = [try JSONDecoder().decode(BrowserLibrary.self, from: Data(row.utf8))]
			model.libraryID = "7"
			model.available = ["title"]
			model.selected = ["title"]
			model.action = .create
			await model.run(.create, client: client) { true }
			#expect(model.uncertain == (scenario == "lost"))
		}
		#expect(writes == (scenario == "lost" ? 1 : 0))
	}

	@Test func oldWindowCannotReleaseANewerLostExport() async throws {
		let operations = ServerOperations()
		let first = ReportsView.Model(operations: operations)
		let second = ReportsView.Model(operations: operations)
		let row = #"{"section_id":"7","section_name":"Lake","section_type":"movie"}"#
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		var writes = 0
		let client = TautulliClient(connection: connection) { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			var payload = "[\(row)]"
			if request.httpMethod == "POST" {
				writes += 1
				guard writes == 1 else { throw URLError(.timedOut) }
				payload = #"{"export_id":42}"#
			}
			return (Data(#"{"response":{"result":"success","data":\#(payload)}}"#.utf8), response)
		}
		for model in [first, second] {
			if model === second {
				#expect(first.job?.id == 42)
				model.reset(try #require(model.reservation))
			}
			model.libraries = [try JSONDecoder().decode(BrowserLibrary.self, from: Data(row.utf8))]
			model.libraryID = "7"
			model.available = ["title"]
			model.selected = ["title"]
			model.action = .create
			await model.run(.create, client: client) { true }
		}
		let old = try #require(first.reservation)
		let lost = try #require(second.reservation)
		#expect(old != lost)
		first.reset(old)
		#expect(first.job == nil)
		#expect(second.uncertain)
		first.action = .create
		await first.run(.create, client: client) { true }
		#expect(writes == 2)
		second.reset(lost)
		#expect(!second.uncertain)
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
		let controller = ReportsShare(file: file, done: {}).controller()
		let completion = try #require(controller.completionWithItemsHandler)
		completion(nil, completed, nil, nil)
		#expect(!FileManager.default.fileExists(atPath: file.url.path))
		#expect(FileManager.default.fileExists(atPath: other.url.path))
	}
}
