import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@MainActor struct PartialExclusionTests {
	enum Reply: Sendable { case partial, lost, unrelated, failedCheck, appeared, lostRead, conflict }

	@Test(arguments: [Reply.partial, .lost, .unrelated, .failedCheck, .appeared, .lostRead, .conflict])
	func resolveOnlyVerifiedOmissions(_ reply: Reply) async throws {
		let server = BulkTransport(reply)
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
		#expect(confirmed == (reply == .lostRead ? nil : Set([7])))
		let attempt = try #require(session.exclusions.pending(8))
		model.leave()
		let next = ListAndMetadata.Model(session: session)
		let other = session.exclusions.reserve(9)
		session.exclusions.markUncertain(9, attempt: other)
		#expect(next.omittedExclusions.keys.sorted() == (reply == .lost || reply == .unrelated ? [] : [8]))
		if reply == .conflict { _ = session.additions.reserve(8) }
		await next.resolveOmissions([8: attempt, 9: other])
		#expect(session.exclusions.pending(9) === other)
		switch reply {
		case .partial, .lostRead:
			#expect(session.exclusions[8] == nil)
			#expect(attempt.confirmation == nil)
			let replacement = session.exclusions.reserve(8)
			session.exclusions.markUncertain(8, attempt: replacement)
			await next.resolveOmissions([8: attempt])
			#expect(session.exclusions.pending(8) === replacement)
		case .appeared:
			#expect(session.exclusions[8] == nil)
			if case .excluded = attempt.confirmation {} else { Issue.record("Expected presence confirmation") }
		case .lost, .unrelated, .failedCheck, .conflict:
			#expect(session.exclusions.pending(8) === attempt)
		}
		#expect(await server.writes == 1)
		#expect(await server.reads == (reply == .lost || reply == .unrelated ? 2 : 3))
	}
}

private actor BulkTransport: RadarrTransport {
	let reply: PartialExclusionTests.Reply
	init(_ reply: PartialExclusionTests.Reply) { self.reply = reply }
	private(set) var writes = 0
	private(set) var reads = 0

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let first = #"[{"id":1,"tmdbId":7,"movieTitle":"One","movieYear":2001}]"#
		let body: String
		if request.httpMethod == "POST" {
			writes += 1
			if reply == .lost { throw URLError(.timedOut) }
			body = reply == .unrelated ? #"[{"id":2,"tmdbId":10,"movieTitle":"Other","movieYear":2003}]"# : first
		} else {
			reads += 1
			if reads == 2 && reply == .lostRead || reads == 3 && reply == .failedCheck { throw URLError(.timedOut) }
			if reads == 3 && reply == .appeared {
				body = #"[{"id":2,"tmdbId":8,"movieTitle":"Two","movieYear":2002}]"#
			} else {
				body = reads == 1 ? "[]" : first
			}
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}
