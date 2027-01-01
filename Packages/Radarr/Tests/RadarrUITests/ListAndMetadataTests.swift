import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@MainActor struct ListAndMetadataTests {
	@Test func restoreBlocksServiceWrites() async {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble())
		let model = ListAndMetadata.Model(session: session)
		let restore = UUID()
		session.adminWrite = restore
		let result = await model.run(writing: true) { _ in true }
		#expect(result == nil)
		#expect(model.problem == nil)
		#expect(session.adminWrite == restore)
	}

	@Test(arguments: [false, true])
	func partialExclusionSurvivesNavigationAndBlocksReplay(lostRead: Bool) async throws {
		let server = ExclusionTransport(lostRead: lostRead)
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let json = #"[{"tmdbId":7,"movieTitle":"One","movieYear":2001},{"tmdbId":8,"movieTitle":"Two","movieYear":2002}]"#
		let rows = try JSONDecoder().decode([ListExclusion].self, from: Data(json.utf8))
		let model = ListAndMetadata.Model(session: session)
		let confirmed = await model.changeExclusions(rows, removing: false)
		if lostRead {
			#expect(confirmed == nil)
			#expect(session.exclusions.pending(7) != nil)
		} else {
			#expect(confirmed == [7])
			#expect(session.exclusions[7] == nil)
		}
		let attempt = try #require(session.exclusions.pending(8))
		model.leave()
		let next = ListAndMetadata.Model(session: session)
		let replay = await next.changeExclusions(rows, removing: false)
		#expect(replay == nil)
		#expect(session.exclusions.pending(8) === attempt)
		await next.checkExclusions()
		#expect(session.exclusions[8] == nil)
		if case .excluded = attempt.confirmation {} else { Issue.record("Missing exclusion confirmation") }
		#expect(await server.writes == 1)
	}

	@Test func destructiveReviewCanBeCancelledWithoutAuthorizingSave() {
		var review = ListAndMetadata.PolicyReview()
		review.stage("removeAndDelete")
		#expect(review.destructive)
		review.cancel()
		#expect(review.take() == nil)
		review.stage("removeAndKeep")
		#expect(review.take() == "removeAndKeep")
		#expect(review.take() == nil)
	}
}

private actor ExclusionTransport: RadarrTransport {
	let lostRead: Bool
	init(lostRead: Bool) { self.lostRead = lostRead }
	private(set) var writes = 0
	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if request.httpMethod == "POST" { writes += 1 }
		let body: String
		if url.lastPathComponent == "paged" {
			body = #"{"page":1,"pageSize":250,"totalRecords":1,"records":[{"id":2,"tmdbId":8}]}"#
		} else if writes > 0, request.httpMethod == "GET", lostRead {
			throw URLError(.timedOut)
		} else {
			body = writes == 0 ? "[]" : #"[{"id":1,"tmdbId":7,"movieTitle":"One","movieYear":2001}]"#
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}
