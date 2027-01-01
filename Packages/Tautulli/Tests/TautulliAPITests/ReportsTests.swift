import Foundation
import Testing

@testable import TautulliAPI

@Suite @MainActor struct ReportsTests {
	private let selection = ReportSelection(section: 7, kind: "movie", fields: ["title"])

	@Test func selectedFieldsAndFailedJob() async throws {
		var calls: [String] = []
		let connection = try Connection(address: "https://example.invalid/base", apiKey: "fixture")
		let client = TautulliClient(connection: connection) { request in
			let url = try #require(request.url)
			let payload: String
			if request.httpMethod == "POST" {
				#expect(url.query == nil)
				let bytes = try #require(request.httpBody)
				let form = try #require(String(data: bytes, encoding: .utf8))
				#expect(form.contains("cmd=export_metadata"))
				#expect(form.contains("metadata_level=0"))
				#expect(form.contains("media_info_level=0"))
				#expect(form.contains("custom_fields=title"))
				#expect(form.contains("section_id=7"))
				#expect(form.contains("file_format=json"))
				calls.append("write")
				payload = #"{"export_id":42}"#
			} else if url.query?.contains("get_export_fields") == true {
				calls.append("fields")
				payload = #"{"metadata_fields":[{"field":"title"},{"field":"locations"}]}"#
			} else {
				#expect(url.query?.contains("get_exports_table") == true)
				#expect(url.query?.contains("section_id=7") == true)
				calls.append("progress")
				payload = #"{"data":[{"export_id":42,"section_id":7,"complete":-1}]}"#
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(#"{"response":{"result":"success","data":\#(payload)}}"#.utf8), response)
		}
		let fields = try await client.reportFields(kind: "movie", authorized: { true })
		#expect(fields == ["title"])
		await #expect(throws: TautulliClient.AuthorizationExpired.self) {
			try await client.startReport(selection, authorized: { false })
		}
		let job = try await client.startReport(selection, authorized: { true })
		#expect(job.id == 42)
		let status = try await client.reportStatus(job, authorized: { true })
		#expect(status == .failed)
		#expect(calls == ["fields", "write", "progress"])
	}

	@Test(arguments: ["title", "title,locations"])
	func readyJobMustMatchReview(fields: String) async throws {
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		let client = TautulliClient(connection: connection) { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let body = """
				{"response":{"result":"success","data":{"data":[
				{"export_id":42,"section_id":"7","media_type":"movie","complete":1,"exists":true,"file_size":21,
				"file_format":"json","individual_files":0,"metadata_level":0,"media_info_level":0,
				"art_level":0,"thumb_level":0,"custom_fields":"\(fields)"}]}}}
				"""
			return (Data(body.utf8), response)
		}
		let job = ReportJob(id: 42, selection: selection)
		if fields == "title" {
			let status = try await client.reportStatus(job, authorized: { true })
			#expect(status == .ready(21))
		} else {
			await #expect(throws: ReportFailure.self) {
				try await client.reportStatus(job, authorized: { true })
			}
		}
	}

	@Test func boundedDownloadRequiresCompleteSelectedJSON() throws {
		let data = Data(#"[{"title":"Sample"}]"#.utf8)
		var download = try ReportDownload(size: data.count, fields: ["title"])
		for byte in data.dropLast() { try download.append(byte) }
		#expect(throws: ReportFailure.self) { try download.finish() }
		try download.append(93)
		#expect(try download.finish() == data)
		#expect(throws: ReportFailure.self) { try download.append(32) }
		#expect(throws: ReportFailure.self) { try ReportDownload(size: ReportDownload.limit + 1, fields: ["title"]) }
		var unexpected = try ReportDownload(size: data.count, fields: ["year"])
		for byte in data { try unexpected.append(byte) }
		#expect(throws: ReportFailure.self) { try unexpected.finish() }
	}
}
