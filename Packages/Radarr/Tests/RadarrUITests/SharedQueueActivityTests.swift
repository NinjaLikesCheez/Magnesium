import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor ActivityTransport: RadarrTransport {
	private(set) var writes: [String] = []

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		if request.httpMethod != "GET" {
			writes.append(request.httpMethod ?? "")
			return (Data(), response)
		}
		#expect(url.lastPathComponent == "queue")
		let row = #"{"id":1,"status":"delay","movieId":7,"title":"Harbor"}"#
		let page = #"{"page":1,"pageSize":2,"totalRecords":1,"records":[\#(row)]}"#
		return (Data(page.utf8), response)
	}
}

@Suite @MainActor struct SharedQueueActivityTests {
	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func siblingInvalidationAtCredentials(invalidate: Bool) async throws {
		let transport = ActivityTransport()
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let first = MovieQueue.Model(session: session, pageSize: 2)
		let sibling = MovieQueue.Model(session: session, pageSize: 2)
		await first.load()
		await sibling.load()
		try #require(sibling.activityItems?.count == 1)
		let review = QueueReview(queue: first, rows: try #require(first.items))
		let before = session.activityRevision
		// Run inside credential resolution, after preflight and before transport authorization.
		session.mutationCredentialWait = {
			await MainActor.run {
				#expect(first.actionIsCurrent)
				#expect(session.historyChanges.queue === sibling)
				if invalidate {
					session.historyChanges.invalidateActivity()
				} else {
					session.historyChanges.revision = UUID()
				}
				#expect(first.actionIsCurrent == !invalidate)
				#expect((sibling.activityItems == nil) == invalidate)
			}
		}
		defer { session.mutationCredentialWait = nil }
		await review.confirm(.remove(.init()), selection: [1])
		let writes = await transport.writes
		if invalidate {
			#expect(session.activityRevision != before)
			#expect(writes.isEmpty)
			#expect(review.reply == .none)
			#expect(review.results == [1: .notSent])
		} else {
			#expect(writes == ["DELETE"])
			#expect(review.reply == .accepted)
			#expect(session.activityRevision != before)
			#expect(sibling.activityItems == nil)
			#expect(review.results == [1: .present])
			#expect(first.activityItems?.count == 1)
		}
	}
}
