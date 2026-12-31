import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor LibraryTransport: RadarrTransport {
	private var holdNextMovie = false
	private var pendingMovie: CheckedContinuation<String, any Error>?

	func suspendNextMovie() { holdNextMovie = true }

	func takeMovieResponse() async throws -> CheckedContinuation<String, any Error> {
		let deadline = ContinuousClock.now + .seconds(5)
		defer {
			holdNextMovie = false
			pendingMovie?.resume(throwing: CancellationError())
			pendingMovie = nil
		}
		while pendingMovie == nil && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		try Task.checkCancellation()
		let response = try #require(pendingMovie, "Timed out waiting for the movie request")
		pendingMovie = nil
		return response
	}

	let coverStarted = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
	private var responses: [String?] = [#"[{"id":9,"title":"Harbor"}]"#, nil, "[]"]

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if url.lastPathComponent == "poster.jpg" {
			await withCheckedContinuation { coverStarted.continuation.yield($0) }
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (try CoverTransport().bytes, response)
		}
		#expect(url.path == "/movies/api/v3/movie")
		let body: String
		if holdNextMovie {
			holdNextMovie = false
			body = try await withCheckedThrowingContinuation { pendingMovie = $0 }
		} else {
			guard !responses.isEmpty, let response = responses.removeFirst() else {
				throw URLError(.notConnectedToInternet)
			}
			body = response
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite struct MoviesTests {
	@MainActor private func library(_ transport: LibraryTransport, defaults: UserDefaults) async throws -> Movies.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return Movies.Model(session: session, defaults: defaults)
	}

	@Test(arguments: [true, false]) @MainActor
	func transportCancellationShowsRetryUnlessTaskCancelled(cancelTask: Bool) async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let transport = LibraryTransport()
		let model = try await library(transport, defaults: defaults)
		await transport.suspendNextMovie()
		let load = Task { await model.refresh() }
		defer { load.cancel() }
		let response = try await transport.takeMovieResponse()
		if cancelTask { load.cancel() }
		response.resume(throwing: URLError(.cancelled))
		await load.value
		#expect(model.movies == nil)
		#expect(model.failed == !cancelTask)
		#expect((model.problem != nil) == !cancelTask)
		await model.refresh()
		#expect(model.movies?.map(\.id) == [9])
		#expect(!model.failed)
		#expect(model.problem == nil)
	}

	@Test(arguments: [true, false]) @MainActor
	func newestRefreshWinsOverLateResponse(staleFailure: Bool) async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let transport = LibraryTransport()
		let model = try await library(transport, defaults: defaults)
		await transport.suspendNextMovie()
		let old = Task { await model.refresh() }
		defer { old.cancel() }
		let response = try await transport.takeMovieResponse()
		await model.refresh()
		let revision = model.revision
		model.selected = 9
		if staleFailure {
			response.resume(throwing: URLError(.timedOut))
		} else {
			response.resume(returning: "[]")
		}
		await old.value
		#expect(model.movies?.map(\.id) == [9])
		#expect(model.selected == 9)
		#expect(model.revision == revision)
		#expect(!model.failed)
		#expect(model.problem == nil)
	}

	@Test(arguments: [true, false]) @MainActor
	func changingConnectionRejectsInFlightCover(forget: Bool) async throws {
		let transport = LibraryTransport()
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let model = Movies.Model(session: session, defaults: defaults)
		await model.refresh()
		let covers = try #require(model.covers)
		#expect(covers.generation == session.generation)
		let poster = MovieCover(movieID: 9, revision: nil)
		let load = Task { try await covers.image(poster) }
		var iterator = transport.coverStarted.stream.makeAsyncIterator()
		let gate = try #require(await iterator.next())
		if forget {
			#expect(editor.forget())
		} else {
			editor.secret = UUID().uuidString
			await editor.test()
			#expect(editor.save())
		}
		gate.resume()
		#expect(model.covers == nil)
		#expect(session.covers?.cache !== covers.cache)
		#expect(session.covers?.generation == (forget ? nil : session.generation))
		await #expect(throws: CancellationError.self) { try await load.value }
		#expect(covers.cached(poster) == nil)
	}

	@Test @MainActor func failureKeepsSnapshotAndSelectionUntilConfirmedRemoval() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let model = try await library(LibraryTransport(), defaults: defaults)
		await model.refresh()
		#expect(model.movies?.map(\.id) == [9])
		let cache = try #require(model.covers?.cache)
		model.selected = 9
		await model.refresh()
		#expect(model.isStale)
		#expect(model.problem != nil)
		#expect(model.selected == 9)
		#expect(model.movies?.map(\.id) == [9])
		await model.refresh()
		#expect(model.selected == nil)
		#expect(model.movies?.isEmpty == true)
		#expect(model.covers?.cache === cache)
		#expect(!model.isStale)
		#expect(model.problem == nil)
	}

	@Test @MainActor func choicesButNotSearchSurvivePerInstallation() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let session = RadarrSession(installationID: UUID(), store: VaultDouble())
		let other = RadarrSession(installationID: UUID(), store: VaultDouble())
		let first = Movies.Model(session: session, defaults: defaults)
		first.search = "Harbor"
		first.choices = MovieChoices(order: .year, filter: .missing, posters: false)
		let restored = Movies.Model(session: session, defaults: defaults)
		#expect(restored.search.isEmpty)
		#expect(restored.choices == first.choices)
		#expect(Movies.Model(session: other, defaults: defaults).choices == MovieChoices())
	}

	private func decode(_ json: String) throws -> [MovieSummary] {
		try JSONDecoder().decode([MovieSummary].self, from: Data(json.utf8))
	}

	@Test func remakesAliasesAndIndependentFacts() async throws {
		let movies = try decode(
			"""
			[{"id":9,"title":"Harbor","year":2024,"monitored":true,"hasFile":false,"isAvailable":false,
			  "alternateTitles":[{"title":"Le Pôrt"}],"sizeOnDisk":0},
			 {"id":7,"title":"Harbor","year":1999,"monitored":false,"hasFile":true,"isAvailable":true,
			  "originalTitle":"Dock","sizeOnDisk":4000},
			 {"id":4,"title":"Harbor","year":0,"hasFile":null}]
			""")
		#expect(movies[0].fileSize == nil)
		#expect(movies[1].fileSize == 4000)
		#expect(movies[2].releaseYear == nil)
		#expect(movies[2].filePresent == nil)
		func ids(_ choices: MovieChoices, _ query: String = "") async throws -> [Int] {
			try await choices.visible(movies, search: query).map(\.id)
		}
		#expect(try await ids(MovieChoices()) == [4, 7, 9])
		#expect(try await ids(MovieChoices(order: .year)) == [9, 7, 4])
		#expect(try await ids(MovieChoices(order: .size)) == [7, 4, 9])
		#expect(try await ids(MovieChoices(filter: .missing), " port ") == [9])
		#expect(try await ids(MovieChoices(filter: .upcoming)) == [9])
		#expect(try await ids(MovieChoices(filter: .unmonitored), "dock") == [7])
		#expect(try await ids(MovieChoices(filter: .monitored), "dock").isEmpty)
	}

	@Test func unverifiedLocationsAreNeitherDownloadedNorMissingAndHaveNoKnownSize() async throws {
		let movies = try decode(
			"""
			[{"id":7,"hasFile":true,"sizeOnDisk":4000}, {"id":8,"hasFile":false},
			 {"id":9,"hasFile":true,"sizeOnDisk":500}, {"id":10,"hasFile":false}]
			""")
		func ids(_ choices: MovieChoices) async throws -> [Int] {
			try await choices.visible(movies, search: "", unverifiedMovieIDs: [7, 8]).map(\.id)
		}
		#expect(try await ids(MovieChoices(filter: .downloaded)) == [9])
		#expect(try await ids(MovieChoices(filter: .missing)) == [10])
		#expect(try await ids(MovieChoices(order: .size)) == [9, 7, 8, 10])
	}

	@Test func largeLibrarySortIsIndependentOfServerOrder() async throws {
		let rows = (1...10_000).reversed().map { #"{"id":\#($0),"title":"Remake","year":2000}"# }
		let movies = try decode("[" + rows.joined(separator: ",") + "]")
		let visible = try await MovieChoices(order: .year).visible(movies, search: "REMAKE")
		#expect(visible.map(\.id) == Array(1...10_000))
	}
}
