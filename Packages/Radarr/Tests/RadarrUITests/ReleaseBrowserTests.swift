import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor ReleaseTransport: RadarrTransport {
	static let reports = """
		[{"guid":"same","indexerId":1,"title":"Orbit","indexer":"North","protocol":"torrent","seeders":null,
		  "age":2,"size":9000000000,"customFormatScore":-50,"rejected":true,"rejections":["Below cutoff"]},
		 {"guid":"same","indexerId":2,"title":"Orbit","indexer":"South","protocol":"torrent","seeders":0,
		  "ageHours":1.5,"size":3000000000,"customFormatScore":0,"temporarilyRejected":true}]
		"""
	nonisolated let paused = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
	private var attempts = 0

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		#expect(url.lastPathComponent == "release")
		let body: String
		switch url.query {
		case "movieId=1":
			await withCheckedContinuation { paused.continuation.yield($0) }
			body = #"[{"guid":"old","indexerId":3}]"#
		case "movieId=2": body = Self.reports
		default:
			#expect(url.query == nil)
			attempts += 1
			if attempts == 2 { throw URLError(.notConnectedToInternet) }
			body = attempts == 1 ? Self.reports : "[]"
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct ReleaseBrowserTests {
	private func model(_ transport: ReleaseTransport) async throws -> ReleaseBrowser.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return ReleaseBrowser.Model(session: session)
	}

	@Test func rejectedReportsStayInspectableAndUnknownPeersSortLast() throws {
		let rows = try JSONDecoder().decode([ReleaseResult].self, from: Data(ReleaseTransport.reports.utf8))
		var options = ReleaseBrowser.Options()
		#expect(options.visible(rows).map(\.indexerId) == [1, 2])
		#expect(rows[0].peerSummary == "Seeders: Unknown · Leechers: Unknown")
		#expect(rows[1].peerSummary == "Seeders: 0 · Leechers: Unknown")
		options.filter = .approved
		#expect(options.visible(rows).isEmpty)
		options.filter = .rejected
		for order in [ReleaseBrowser.Options.Order.seeders, .score, .smallest, .newest] {
			options.order = order
			#expect(options.visible(rows).map(\.indexerId) == [2, 1])
		}
	}

	@Test func failedRefreshKeepsSelectionAndStaleSnapshotUntilRetry() async throws {
		let browser = try await model(ReleaseTransport())
		await browser.load(.rss)
		let row = try #require(browser.items?.last)
		browser.selected = row.id
		await browser.load(.rss)
		#expect(browser.problem == .offline)
		browser.problem = nil
		#expect(browser.isStale)
		#expect(browser.selectedItem?.indexer == "South")
		await browser.load(.rss)
		#expect(!browser.isStale)
		#expect(browser.items?.isEmpty == true)
		#expect(browser.selected == row.id)
		#expect(browser.selectedItem == nil)
	}

	@Test func lateMovieCannotReplaceNewScopeOrItsSelection() async throws {
		let transport = ReleaseTransport()
		let browser = try await model(transport)
		await browser.load(.rss)
		browser.selected = browser.items?.first?.id
		let slow = Task {
			defer { transport.paused.continuation.finish() }
			await browser.load(.movie(1))
		}
		var iterator = transport.paused.stream.makeAsyncIterator()
		let resume = try #require(await iterator.next())
		#expect(browser.items == nil && browser.selected == nil)
		await browser.load(.movie(2))
		browser.selected = browser.items?.last?.id
		#expect(browser.review?.expired == true)
		resume.resume()
		await slow.value
		#expect(browser.review?.expired == true)
		#expect(browser.items?.count == 2)
		#expect(browser.selectedItem?.indexerId == 2)
		#expect(browser.problem == nil)
	}
}
