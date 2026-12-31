import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor WantedTransport: RadarrTransport {
	var pages: [String?]
	private(set) var requestedPages: [Int] = []
	var profiles: [String?]
	var pending: AsyncStream<CheckedContinuation<Void, Never>>.Continuation?
	var pauseProfiles = false
	var skipNextPage = false

	init(_ pages: [String?], profiles: [String?] = []) {
		self.pages = pages
		self.profiles = profiles
	}

	func suspendNextRequest(
		profiles: Bool = false, afterNextPage: Bool = false
	) -> AsyncStream<CheckedContinuation<Void, Never>> {
		let (stream, continuation) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		pauseProfiles = profiles
		skipNextPage = afterNextPage
		pending = continuation
		return stream
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(request.httpMethod == "GET")
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let body: String?
		let isProfile = url.lastPathComponent == "qualityprofile"
		if isProfile {
			try #require(!profiles.isEmpty)
			body = profiles.removeFirst()
		} else {
			let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
			let page = try #require(query?.first { $0.name == "page" }?.value)
			requestedPages.append(try #require(Int(page)))
			try #require(!pages.isEmpty)
			body = pages.removeFirst()
		}
		if !isProfile, skipNextPage {
			skipNextPage = false
		} else if let pending, pauseProfiles == isProfile {
			self.pending = nil
			await withCheckedContinuation { continuation in
				pending.yield(continuation)
				pending.finish()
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

	@Test func selectingEveryLoadedRowNeverBroadensToLibrary() async throws {
		let wanted = try await model(WantedTransport([first]))
		wanted.filter.monitored = false
		await wanted.load()
		#expect(wanted.selectedSearch == nil)
		wanted.toggleSelection(9)
		wanted.toggleSelection(4)
		let selected = try #require(wanted.selectedSearch)
		#expect(selected.request == .moviesSearch([4, 9]))
		#expect(wanted.librarySearch?.request == .missingMoviesSearch)
		wanted.filter.source = .cutoff
		#expect(wanted.selectedSearch == nil)
		#expect(wanted.librarySearch?.request == .cutoffUnmetMoviesSearch)
		try #require(ConnectionForm.Model(session: wanted.session).forget())
		#expect(wanted.librarySearch == nil)
		await selected.confirm()
		#expect(wanted.session.commands.jobs.isEmpty)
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
		wanted.toggleSelection(2)
		wanted.toggleSelection(4)
		#expect(wanted.selectionScope == .movies([4, 2]))
		#expect(wanted.libraryScope == .entireList(.missing))
		await wanted.load()
		#expect(wanted.movies?.isEmpty == true)
		#expect(wanted.selectionScope == nil)
		#expect(wanted.destination == 4)
	}

	private let original = #"{"page":1,"pageSize":2,"totalRecords":7,"records":[{"id":1},{"id":2}]}"#
	private let second = #"{"page":2,"pageSize":2,"totalRecords":7,"records":[{"id":3},{"id":4}]}"#
	private let shifted = #"{"page":1,"pageSize":2,"totalRecords":5,"records":[{"id":2},{"id":3}]}"#
	private let rewind = #"{"page":2,"pageSize":2,"totalRecords":5,"records":[{"id":4},{"id":5}]}"#

	private let five = #"{"page":1,"pageSize":2,"totalRecords":5,"records":[{"id":1},{"id":2}]}"#
	private let remaining = #"{"page":1,"pageSize":2,"totalRecords":4,"records":[{"id":2},{"id":3}]}"#
	private let lastFour = #"{"page":2,"pageSize":2,"totalRecords":4,"records":[{"id":4},{"id":5}]}"#

	@Test func shrinkingTotalWithoutRewindRebuildsThroughRequestedPage() async throws {
		let transport = WantedTransport([five, lastFour, remaining, lastFour])
		let wanted = try await model(transport)
		await wanted.load()
		wanted.toggleSelection(1)
		wanted.destination = 1
		try #require(wanted.selectionScope == .movies([1]))
		await wanted.load(page: 2)
		#expect(wanted.movies?.map(\.id) == [2, 3, 4, 5])
		#expect(wanted.selection.isEmpty)
		#expect(wanted.selectionScope == nil)
		#expect(wanted.destination == 1)
		#expect(wanted.nextPage == nil)
		#expect(wanted.problem == nil)
		#expect(await transport.requestedPages == [1, 2, 1, 2])
	}

	@Test func secondShrinkDuringRebuildOffersRetryInsteadOfMixingPages() async throws {
		let shorter = #"{"page":2,"pageSize":2,"totalRecords":3,"records":[{"id":5}]}"#
		let transport = WantedTransport([five, lastFour, remaining, shorter])
		let wanted = try await model(transport)
		await wanted.load()
		wanted.toggleSelection(1)
		await wanted.load(page: 2)
		#expect(wanted.movies?.map(\.id) == [1, 2])
		#expect(wanted.selectionScope == .movies([1]))
		#expect(wanted.failedPage == 1)
		#expect(await transport.requestedPages == [1, 2, 1, 2])
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func interruptedRebuildNeverPublishesPartialRows(refresh: Bool) async throws {
		let transport = WantedTransport([five, lastFour, remaining, empty])
		let wanted = try await model(transport)
		await wanted.load()
		wanted.toggleSelection(1)
		var pending = await transport.suspendNextRequest(afterNextPage: true).makeAsyncIterator()
		let load = Task { await wanted.load(page: 2) }
		let response = try #require(await pending.next())
		#expect(wanted.movies?.map(\.id) == [1, 2])
		if refresh { await wanted.load() } else { load.cancel() }
		response.resume()
		await load.value
		#expect(wanted.movies?.map(\.id) == (refresh ? [] : [1, 2]))
		#expect(wanted.selection == (refresh ? [] : [1]))
		#expect(wanted.nextPage == (refresh ? nil : 2))
		#expect(wanted.problem == nil)
		#expect(!wanted.loading)
		#expect(await transport.requestedPages == (refresh ? [1, 2, 1, 1] : [1, 2, 1]))
	}

	@Test func rewindReplacesStalePrefixAndKeepsOnlySurvivingSelection() async throws {
		let transport = WantedTransport([original, second, lastFour, remaining, lastFour])
		let wanted = try await model(transport)
		await wanted.load()
		await wanted.load(page: 2)
		wanted.toggleSelection(1)
		wanted.toggleSelection(3)
		try #require(wanted.selectionScope == .movies([1, 3]))
		await wanted.load(page: 3)
		#expect(wanted.movies?.map(\.id) == [2, 3, 4, 5])
		#expect(wanted.selection == [3])
		#expect(wanted.selectionScope == .movies([3]))
		#expect(wanted.nextPage == nil)
		#expect(wanted.problem == nil)
		#expect(await transport.requestedPages == [1, 2, 3, 1, 2])
	}

	@Test func rewindWithKnownMoreLeavesTheNextPageReachable() async throws {
		let transport = WantedTransport([original, second, rewind, shifted, rewind, tail])
		let wanted = try await model(transport)
		await wanted.load()
		await wanted.load(page: 2)
		wanted.toggleSelection(1)
		wanted.toggleSelection(3)
		await wanted.load(page: 3)
		#expect(wanted.selection == [3])
		#expect(wanted.selectionScope == .movies([3]))
		#expect(wanted.nextPage == 3)
		await wanted.load(page: 3)
		#expect(wanted.movies?.map(\.id) == [2, 3, 4, 5, 6])
		#expect(wanted.nextPage == nil)
		#expect(await transport.requestedPages == [1, 2, 3, 1, 2, 3])
	}

	private let third = #"{"page":3,"pageSize":2,"totalRecords":7,"records":[{"id":5},{"id":6}]}"#
	private let tail = #"{"page":3,"pageSize":2,"totalRecords":5,"records":[{"id":6}]}"#

	@Test(arguments: [false, true])
	func advancingPageWithoutNewIDsOffersBoundedRetry(rebuilding: Bool) async throws {
		let repeated = #"{"page":2,"pageSize":2,"totalRecords":5,"records":[{"id":1},{"id":2}]}"#
		let corrected = #"{"page":2,"pageSize":2,"totalRecords":5,"records":[{"id":3},{"id":4}]}"#
		let prefix = rebuilding ? [original, second, rewind, five, repeated, five] : [five, repeated]
		let transport = WantedTransport(prefix + [corrected, tail])
		let wanted = try await model(transport)
		await wanted.load()
		if rebuilding { await wanted.load(page: 2) }
		wanted.toggleSelection(2)
		await wanted.load(page: rebuilding ? 3 : 2)
		#expect(await transport.requestedPages == (rebuilding ? [1, 2, 3, 1, 2] : [1, 2]))
		#expect(wanted.movies?.map(\.id) == (rebuilding ? [1, 2, 3, 4] : [1, 2]))
		#expect(wanted.selectionScope == .movies([2]))
		#expect(wanted.problem != nil)
		let retry = try #require(wanted.failedPage)
		#expect(retry == (rebuilding ? 1 : 2))
		await wanted.load(page: retry)
		if rebuilding { await wanted.load(page: 2) }
		#expect(wanted.nextPage == 3)
		await wanted.load(page: 3)
		#expect(wanted.movies?.map(\.id) == [1, 2, 3, 4, 6])
		#expect(wanted.nextPage == nil)
		#expect(wanted.failedPage == nil)
		#expect(wanted.problem == nil)
		#expect(await transport.requestedPages == (rebuilding ? [1, 2, 3, 1, 2, 1, 2, 3] : [1, 2, 2, 3]))
	}

	@Test func repeatedBoundaryWithOutstandingRecordsOffersBoundedRetry() async throws {
		let transport = WantedTransport([original, second, third, rewind, shifted, rewind, rewind, shifted, rewind, tail])
		let wanted = try await model(transport)
		for page in 1...3 { await wanted.load(page: page) }
		wanted.toggleSelection(1)
		wanted.toggleSelection(3)
		await wanted.load(page: 4)
		#expect(await transport.requestedPages == [1, 2, 3, 4, 1, 2, 3])
		#expect(wanted.movies?.map(\.id) == [1, 2, 3, 4, 5, 6])
		#expect(wanted.selectionScope == .movies([1, 3]))
		#expect(wanted.problem != nil)
		let retry = try #require(wanted.failedPage)
		#expect(retry == 1)
		await wanted.load(page: retry)
		#expect(wanted.selectionScope == .movies([3]))
		for _ in 0..<2 {
			let page = try #require(wanted.nextPage)
			await wanted.load(page: page)
		}
		#expect(wanted.movies?.map(\.id) == [2, 3, 4, 5, 6])
		#expect(wanted.selectionScope == .movies([3]))
		#expect(wanted.nextPage == nil)
		#expect(wanted.failedPage == nil)
		#expect(wanted.problem == nil)
		#expect(await transport.requestedPages == [1, 2, 3, 4, 1, 2, 3, 1, 2, 3])
	}

	@Test(arguments: [false, true])
	func rebuildAcceptsShortTailOrRepeatedFullLastPage(exactMultiple: Bool) async throws {
		let transport = WantedTransport([original, second, third, rewind, shifted, rewind, exactMultiple ? lastFour : tail])
		let wanted = try await model(transport)
		for page in 1...4 { await wanted.load(page: page) }
		let expected = exactMultiple ? [2, 3, 4, 5] : [2, 3, 4, 5, 6]
		#expect(wanted.movies?.map(\.id) == expected)
		#expect(wanted.nextPage == nil)
		#expect(wanted.failedPage == nil)
		#expect(wanted.problem == nil)
		#expect(await transport.requestedPages == [1, 2, 3, 4, 1, 2, 3])
	}

	@Test func failedRebuildKeepsRowsAndSelectionUntilRetryFromPageOne() async throws {
		let retry = #"{"page":1,"pageSize":2,"totalRecords":1,"records":[{"id":3}]}"#
		let transport = WantedTransport([original, second, rewind, shifted, nil, retry])
		let wanted = try await model(transport)
		await wanted.load()
		await wanted.load(page: 2)
		wanted.toggleSelection(1)
		wanted.toggleSelection(3)
		await wanted.load(page: 3)
		#expect(wanted.movies?.map(\.id) == [1, 2, 3, 4])
		#expect(wanted.selectionScope == .movies([1, 3]))
		#expect(wanted.problem == .offline)
		let page = try #require(wanted.failedPage)
		#expect(page == 1)
		await wanted.load(page: page)
		#expect(wanted.movies?.map(\.id) == [3])
		#expect(wanted.selectionScope == .movies([3]))
		#expect(wanted.failedPage == nil)
		#expect(wanted.problem == nil)
		#expect(await transport.requestedPages == [1, 2, 3, 1, 2, 1])
	}

	@Test func selectionFollowsIDsAcrossReorderingAndNeverOpensDetails() async throws {
		let reordered = #"{"page":1,"pageSize":2,"totalRecords":2,"records":[{"id":4},{"id":9}]}"#
		let wanted = try await model(WantedTransport([first, reordered]))
		await wanted.load()
		wanted.toggleSelection(4)
		wanted.toggleSelection(9)
		#expect(wanted.destination == nil)
		#expect(wanted.selectionScope == .movies([9, 4]))
		wanted.destination = 9
		await wanted.load()
		#expect(wanted.selectionScope == .movies([4, 9]))
		wanted.toggleSelection(9)
		#expect(wanted.destination == 9)
		wanted.destination = nil
		#expect(wanted.selectionScope == .movies([4]))
		wanted.toggleSelection(4)
		#expect(wanted.selection.isEmpty)
		wanted.toggleSelection(9)
		wanted.filter.monitored = false
		#expect(wanted.selection.isEmpty)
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
		#expect(movie.wantedFile(edits: wanted.edits) == "On disk: SD")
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

	@Test func cancelledProfilesCanRetryWithoutReplacingLoadedPages() async throws {
		let last = #"{"page":2,"pageSize":2,"totalRecords":3,"records":[{"id":2,"qualityProfileId":3}]}"#
		let profile = #"[{"id":3,"cutoff":5,"items":[{"quality":{"id":5,"name":"UHD"}}]}]"#
		let transport = WantedTransport([first, last], profiles: [profile, profile])
		let wanted = try await model(transport)
		await wanted.load()
		var pending = await transport.suspendNextRequest(profiles: true).makeAsyncIterator()
		let load = Task { await wanted.load(page: 2) }
		let response = try #require(await pending.next())
		wanted.toggleSelection(2)
		load.cancel()
		response.resume()
		await load.value
		let movie = try #require(wanted.movies?.last)
		#expect(wanted.target(for: movie) == nil)
		#expect(wanted.targetsUnavailable)
		#expect(wanted.problem == nil)
		#expect(!wanted.loading)
		await wanted.retryTargets()
		#expect(wanted.target(for: movie) == "UHD")
		#expect(!wanted.targetsUnavailable)
		#expect(wanted.movies?.map(\.id) == [9, 4, 2])
		#expect(wanted.selectionScope == .movies([2]))
	}

	@Test func cancellationDoesNotReplaceLoadedMoviesOrReportAnError() async throws {
		let transport = WantedTransport([first, empty])
		let wanted = try await model(transport)
		await wanted.load()
		var pending = await transport.suspendNextRequest().makeAsyncIterator()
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
		var pending = await transport.suspendNextRequest().makeAsyncIterator()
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
