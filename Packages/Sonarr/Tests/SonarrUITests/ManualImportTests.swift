import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

private func sampleFiles() throws -> [ImportRow] {
	let raw = """
		[{"path":"/drop/show.mkv","series":{"id":4,"title":"Sky","path":"/TV/Sky","monitored":true},
		"downloadId":"download-A","episodeFileId":22,"seasonNumber":1,
		"episodes":[{"id":7,"seasonNumber":1,"episodeNumber":1,"monitored":true,"hasFile":true},
		{"id":8,"seasonNumber":1,"episodeNumber":2,"monitored":true,"hasFile":false}],
		"languages":[{"id":1,"name":"English"}],"quality":{"quality":{"id":2,"name":"HD"}},
		"releaseType":"multiEpisode","indexerFlags":1},{"path":"/drop/other.mkv","rejections":[{"reason":"No match"}]}]
		"""
	return try JSONDecoder().decode([ImportRow].self, from: Data(raw.utf8))
}

@Test func selectedOnlyAndPreservesDownloadAndFileIDs() async throws {
	let files = try sampleFiles()
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(request.httpMethod == "POST")
			#expect(url.path == "/api/v3/command")
			let body = try #require(request.httpBody)
			let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
			#expect(payload["name"] as? String == "ManualImport")
			#expect(payload["importMode"] as? String == "auto")
			let rows = try #require(payload["files"] as? [[String: Any]])
			#expect(rows.count == 1)
			#expect(rows[0]["episodeIds"] as? [Int] == [7, 8])
			#expect(rows[0]["episodeFileId"] as? Int == 22)
			#expect(rows[0]["downloadId"] as? String == "download-A")
			let json = #"{"id":42,"name":"ManualImport","status":"queued"}"#
			return (
				Data(json.utf8), try #require(HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil))
			)
		})
	await #expect(throws: Failure.invalidResponse) { try await client.manualImport(files, mode: .move) }
	let job = try await client.manualImport([files[0]], mode: .auto)
	#expect(job.id == 42)
}

@MainActor @Test func partialImportNeedsEvidenceForEachEpisode() throws {
	let files = try sampleFiles()
	let raw = """
		[{"id":1,"date":"2026-01-01","seriesId":4,"episodeId":7,"eventType":"downloadFolderImported",
		"data":{"droppedPath":"/drop/show.mkv"}},
		{"id":2,"date":"2026-01-01","seriesId":4,"episodeId":8,"eventType":"downloadFolderImported",
		"data":{"DroppedPath":"/drop/show.mkv"}}]
		"""
	let events = try JSONDecoder().decode([HistoryEvent].self, from: Data(raw.utf8))
	#expect(!files[0].confirmed(by: [events[0]]))
	let model = Discovery()
	model.rows = files
	model.selection = Set(files.map(\.id))
	model.reconcile(files, events: events)
	#expect(model.rows.map(\.id) == [files[1].id])
	#expect(model.selection.isEmpty)
	#expect(model.uncertain == [files[1].id])
}

@MainActor @Test func oldEditsCannotOverwriteNewMatches() async throws {
	let (started, signal) = AsyncStream<Void>.makeStream()
	let (wait, gate) = AsyncStream<Void>.makeStream()
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/manualimport")
			#expect(request.httpMethod == "POST")
			let data = try #require(request.httpBody)
			let submitted = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
			let ids = try #require(submitted.first?["episodeIds"] as? [Int])
			let old = ids == [7]
			if old { signal.finish(); for await _ in wait {} }
			let raw = """
				[{"path":"/drop/show.mkv","seasonNumber":1,"releaseGroup":"new","customFormatScore":\(old ? 1:5),
				"episodes":[{"id":\(old ? 7:8),"seasonNumber":1,"episodeNumber":2,"monitored":true,"hasFile":false}],
				"quality":{"quality":{"id":2}},"languages":[{"id":1}],"rejections":[]}]
				"""
			return (
				Data(raw.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let model = Discovery()
	let files = try sampleFiles()
	model.rows = files
	var first = ImportEdits()
	first.episodes = [7]
	let slow = Task { await model.recheck([files[0]], edits: first, client: client) }
	for await _ in started {}
	var last = ImportEdits()
	last.episodes = [8]
	let applied = await model.recheck([files[0]], edits: last, client: client)
	gate.finish()
	let stale = await slow.value
	#expect(applied && !stale)
	#expect(model.rows[0].episodes?.first?.id == 8)
	#expect(model.rows[0].customFormatScore == 5)
	#expect(model.rows[0].episodeFileId == 22)
	#expect(model.rows[0].downloadId == "download-A")
}
