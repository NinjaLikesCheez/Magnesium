import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor GrabTransport: RadarrTransport {
	let status: Int
	private(set) var writes: [Data] = []
	private(set) var reads: [String] = []
	init(_ status: Int) { self.status = status }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		var code = 200
		let body: String
		if request.httpMethod == "POST" {
			#expect(url.lastPathComponent == "release")
			let data = try #require(request.httpBody)
			writes.append(data)
			if status == 0 { throw URLError(.timedOut) }
			code = status
			body = try #require(String(data: data, encoding: .utf8))
		} else {
			#expect(request.httpMethod == "GET")
			reads.append(url.lastPathComponent)
			switch url.lastPathComponent {
			case "release":
				body = """
					[{"guid":"r","indexerId":1,"title":"Orbit","indexer":"North","approved":true,"mappedMovieId":7},
					 {"guid":"r","indexerId":2,"title":"Orbit","indexer":"South","rejected":true}]
					"""
			case "movie": body = #"[{"id":7,"title":"Orbit","year":2000},{"id":8,"title":"Orbit","year":2026}]"#
			case "queue":
				body = """
					{"page":1,"pageSize":50,"totalRecords":1,"records":[
					{"id":1,"movieId":8,"title":"Orbit","indexer":"North"}]}
					"""
			case "history":
				#expect(url.query?.contains("movieIds=8") == true)
				body = """
					{"page":1,"pageSize":50,"totalRecords":1,"records":[
					{"id":2,"movieId":8,"sourceTitle":"Orbit","eventType":"grabbed","data":{"Guid":"r","IndexerId":"2"}}]}
					"""
			default: throw URLError(.unsupportedURL)
			}
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct ReleaseReviewTests {
	private func session(_ transport: GrabTransport) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	private func select(_ browser: ReleaseBrowser.Model) async throws -> ReleaseReview.Model {
		browser.selected = browser.items?.last?.id
		let review = try #require(browser.review)
		await review.loadMovies()
		return review
	}

	@Test(arguments: [0, 200]) func unmatchedRequiresChoiceOverrideAndSingleConfirmation(status: Int) async throws {
		let spy = GrabTransport(status)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.rss)
		let review = try await select(browser)
		#expect(review.movieID == nil)
		#expect(review.confirmation == nil)
		review.movieID = 8
		#expect(review.confirmation == nil)
		review.overrideRejection = true
		let confirmation = try #require(review.confirmation)
		#expect(confirmation.movie.contains("2026"))
		review.movieID = 7
		await review.submit(confirmation)
		#expect(await spy.writes.isEmpty)
		review.movieID = 8
		review.overrideRejection = true
		let current = try #require(review.confirmation)
		await review.submit(current)
		await review.submit(current)
		#expect(review.attempt?.state == (status == 0 ? .uncertain : .accepted))
		#expect(review.attempt?.queueMatch == false)
		#expect(review.attempt?.historyMatch == true)
		#expect(await spy.reads.suffix(2).sorted() == ["history", "queue"])
		let other = ReleaseBrowser.Model(session: connection)
		await other.load(.movie(8))
		let reopened = try await select(other)
		#expect(reopened.confirmation == nil)
		await reopened.checkActivity()
		#expect(await spy.writes.count == 1)
		let data = try #require(await spy.writes.first)
		let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(fields["indexerId"] as? Int == 2)
		#expect(fields["movieId"] as? Int == 8)
		#expect(fields["shouldOverride"] == nil)
	}

	@Test func conflictIsNotReportedAsAnExpiredCacheOrRetried() async throws {
		let spy = GrabTransport(409)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.movie(7))
		browser.selected = browser.items?.first?.id
		let review = try #require(browser.review)
		await review.loadMovies()
		let selection = try #require(review.confirmation)
		#expect(selection.movieID == 7)
		#expect(!selection.overriding)
		await review.submit(selection)
		#expect(review.problem == .grabRejected)
		#expect(!review.expired)
		await review.submit(selection)
		#expect(await spy.writes.count == 1)
	}

	@Test func expiredRequiresFreshSearchReselectionAndNewConfirmation() async throws {
		let spy = GrabTransport(404)
		let connection = try await session(spy)
		let browser = ReleaseBrowser.Model(session: connection)
		await browser.load(.rss)
		let review = try await select(browser)
		review.movieID = 8
		review.overrideRejection = true
		let original = try #require(review.confirmation)
		await review.submit(original)
		#expect(review.expired)
		#expect(try await select(browser).expired)
		await browser.searchAgain()
		#expect(browser.selected == nil)
		let fresh = try await select(browser)
		#expect(fresh.movieID == nil && !fresh.overrideRejection)
		fresh.movieID = 8
		fresh.overrideRejection = true
		await fresh.submit(original)
		#expect(fresh.confirmation != nil)
		let pending = try #require(fresh.confirmation)
		connection.invalidateForRemoval(removed: true)
		await fresh.submit(pending)
		#expect(await spy.writes.count == 1)
		#expect(await spy.reads.filter { $0 == "release" }.count == 2)
	}
}
