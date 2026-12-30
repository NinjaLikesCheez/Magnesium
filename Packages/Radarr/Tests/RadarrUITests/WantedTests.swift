import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor WantedTransport: RadarrTransport {
	var pages: [String?]
	var profiles: [String?]
	var pending: AsyncStream<CheckedContinuation<Void, Never>>.Continuation?

	init(_ pages: [String?], profiles: [String?] = []) {
		self.pages = pages
		self.profiles = profiles
	}

	func suspendNextPage() -> AsyncStream<CheckedContinuation<Void, Never>> {
		let (stream, continuation) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		pending = continuation
		return stream
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(request.httpMethod == "GET")
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let body: String?
		if url.lastPathComponent == "qualityprofile" {
			try #require(!profiles.isEmpty)
			body = profiles.removeFirst()
		} else {
			try #require(!pages.isEmpty)
			body = pages.removeFirst()
			if let pending {
				self.pending = nil
				await withCheckedContinuation { continuation in
					pending.yield(continuation)
					pending.finish()
				}
			}
		}
		guard let body else { throw URLError(.notConnectedToInternet) }
		let status = body == "unsupported" ? 404 : 200
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct WantedTests {
	private let first = """
		{"page":1,"pageSize":2,"totalRecords":3,"records":[
		{"id":9,"monitored":true,"isAvailable":false,"hasFile":false},
		{"id":4,"monitored":true,"isAvailable":true,"hasFile":false}]}
		"""
	private let empty = #"{"page":1,"pageSize":2,"totalRecords":0,"records":null}"#

	private func model(_ transport: WantedTransport) async throws -> WantedMovies.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return WantedMovies.Model(session: session, pageSize: 2)
	}

	@Test func pagingRetryAndImportKeepNavigationSeparateFromSelection() async throws {
		let last = #"{"page":2,"pageSize":2,"totalRecords":3,"records":[{"id":2}]}"#
		let wanted = try await model(WantedTransport([first, nil, last, empty]))
		await wanted.load()
		#expect(wanted.movies?.map(\.wantedAvailability) == ["Not yet available", "Available"])
		#expect(wanted.nextPage == 2)
		wanted.destination = 4
		await wanted.load(page: 2)
		#expect(wanted.failedPage == 2)
		#expect(wanted.problem == .offline)
		#expect(wanted.movies?.map(\.id) == [9, 4])
		await wanted.load(page: 2)
		#expect(wanted.movies?.map(\.id) == [9, 4, 2])
		#expect(wanted.nextPage == nil)
		wanted.selection = [2, 4]
		#expect(wanted.selectionScope == .movies([4, 2]))
		#expect(wanted.libraryScope == .entireList(.missing))
		await wanted.load()
		#expect(wanted.movies?.isEmpty == true)
		#expect(wanted.selectionScope == nil)
		#expect(wanted.destination == 4)
	}

	@Test func profileChangesAndFailuresNeverMislabelTheCurrentFile() async throws {
		let page = """
			{"page":1,"pageSize":2,"totalRecords":1,"records":[{"id":9,"qualityProfileId":3,
			"hasFile":true,"movieFile":{"quality":{"quality":{"name":"SD"}}}}]}
			"""
		let group = #"[{"id":3,"upgradeAllowed":true,"cutoff":1001,"items":[{"id":1001,"name":"HD"}]}]"#
		let quality = #"[{"id":3,"cutoff":5,"items":[{"quality":{"id":5,"name":"UHD"}}]}]"#
		let wanted = try await model(WantedTransport([page, page, page], profiles: [group, quality, nil]))
		wanted.filter.source = .cutoff
		wanted.filter.monitored = false
		await wanted.load()
		let movie = try #require(wanted.movies?.first)
		#expect(movie.wantedFile == "On disk: SD")
		#expect(wanted.target(for: movie) == "HD")
		wanted.destination = 9
		wanted.destination = nil
		#expect(wanted.filter == .init(source: .cutoff, monitored: false))
		#expect(wanted.libraryScope == .entireList(.cutoff))
		await wanted.load()
		#expect(wanted.target(for: movie) == "UHD")
		await wanted.load()
		#expect(wanted.target(for: movie) == nil)
		#expect(wanted.targetsUnavailable)
		#expect(wanted.movies?.first?.id == 9)
	}

	@Test func cancellationDoesNotReplaceLoadedMoviesOrReportAnError() async throws {
		let transport = WantedTransport([first, empty])
		let wanted = try await model(transport)
		await wanted.load()
		var pending = await transport.suspendNextPage().makeAsyncIterator()
		let refresh = Task { await wanted.load() }
		let response = try #require(await pending.next())
		refresh.cancel()
		response.resume()
		await refresh.value
		#expect(wanted.movies?.map(\.id) == [9, 4])
		#expect(wanted.problem == nil)
		#expect(!wanted.loading)
	}

	@Test func latestRefreshWinsAndChangingSourceClearsOldResults() async throws {
		let transport = WantedTransport([first, empty, "unsupported"])
		let wanted = try await model(transport)
		var pending = await transport.suspendNextPage().makeAsyncIterator()
		let older = Task { await wanted.load() }
		let response = try #require(await pending.next())
		await wanted.load()
		response.resume()
		await older.value
		#expect(wanted.movies?.isEmpty == true)
		wanted.filter.source = .cutoff
		#expect(wanted.movies == nil)
		await wanted.load()
		#expect(wanted.problem == .unsupported)
	}
}
