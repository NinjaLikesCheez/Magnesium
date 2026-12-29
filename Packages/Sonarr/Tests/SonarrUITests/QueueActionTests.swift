import Foundation
import SonarrAPI
import Synchronization
import Testing

@testable import SonarrUI

private func snapshot() throws -> [QueueEntry] {
	let json = """
		[{"id":9,"downloadId":"pack","seriesId":2,"episodeId":4,"status":"downloading"},
		{"id":10,"downloadId":"pack","seriesId":2,"episodeId":5,"status":"downloading"},
		{"id":11,"status":"delay"},{"id":12,"status":"downloadClientUnavailable"}]
		"""
	return try JSONDecoder().decode([QueueEntry].self, from: Data(json.utf8))
}
@Test func queueReviewChecksEntirePackAndStaleRows() async throws {
	let rows = try snapshot()
	let remove = QueueReview(selected: [rows[0]], removing: true)
	let affected = try remove.affected(in: rows)
	#expect(affected.map(\.id) == [9, 10])
	#expect(throws: Failure.path) { try remove.validate(affected, against: [rows[0]]) }
	let grab = QueueReview(selected: rows, removing: false)
	#expect(grab.targets.map(\.id) == [11, 12])
	var choice = QueueChange()
	choice.block = .only
	try await checkingQuery([
		"removeFromClient": "false", "blocklist": "true", "skipRedownload": "true", "changeCategory": "false",
	]).applyQueue(affected, removal: choice)
	choice.block = .replace
	try await checkingQuery([
		"removeFromClient": "false", "blocklist": "true", "skipRedownload": "false", "changeCategory": "false",
	]).applyQueue(affected, removal: choice)
	#expect(!choice.valid(rows))
	choice.method = .category
	#expect(!choice.valid(affected))
}

@Test func partialQueueGrabNeverReplaysAndOnlySendsQueueIDs() async throws {
	let rows = try snapshot()
	let calls = Mutex<[String]>([])
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			calls.withLock { $0.append(url.path) }
			let data = try #require(request.httpBody)
			let payload = try JSONDecoder().decode([String: [Int]].self, from: data)
			#expect(payload["ids"] == [11, 12])
			throw Failure.path
		})
	let review = QueueReview(selected: rows, removing: false)
	await #expect(throws: Failure.path) { try await client.applyQueue(review.targets, removal: nil) }
	#expect(calls.withLock { $0 } == ["/api/v3/queue/grab/bulk"])
}
