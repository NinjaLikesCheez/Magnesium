import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@Test func scanScopesDoNotRedirectToLibrary() throws {
	let queued = try ImportSource.download("abc", "/media").query(filterExisting: true)
	#expect(queued.map(\.name) == ["downloadId", "filterExistingFiles"])
	let path = try ImportSource.folder("/share").query(filterExisting: false)
	#expect(path.map(\.name) == ["folder", "filterExistingFiles"])
	let library = try ImportSource.library(5, 0).query(filterExisting: true)
	#expect(library.map(\.value) == ["5", "0"])
}

@MainActor @Test func stalePreviewCannotReplaceNewFilesOrCommit() async throws {
	let (started, signal) = AsyncStream<Void>.makeStream()
	let (wait, gate) = AsyncStream<Void>.makeStream()
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(request.httpMethod == "GET")
			#expect(url.path.hasSuffix("/manualimport"))
			let old = url.query?.contains("old") == true
			if old { signal.finish(); for await _ in wait {} }
			let json = old ? "[]" : #"[{"path":"new.mkv","rejections":[{"reason":"No match"}]}]"#
			return (
				Data(json.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let model = Discovery()
	let task = Task { await model.load(.folder("old"), filter: true, client: client) }
	for await _ in started {}
	await model.load(.download("D", nil), filter: false, client: client)
	gate.finish()
	await task.value
	#expect(model.rows.first?.blocked == true)
	#expect(model.rows.first?.downloadId == "D")
	#expect(model.rows.first?.matched == false)
}
