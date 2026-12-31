import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor DetailTransport: RadarrTransport {
	private(set) var requests: [String] = []
	private var movieStatus = 200
	private var movieBody: String?
	private var filesBody = "[]"
	private var filesStatus = 200
	private var pausedRoute = "9"
	private var cancelledRoutes: Set<String> = []
	private var pause: AsyncStream<CheckedContinuation<Void, Never>>.Continuation?

	func setMovie(_ body: String, status: Int = 200) {
		movieBody = body
		movieStatus = status
	}

	func setFiles(_ body: String, status: Int = 200) {
		filesBody = body
		filesStatus = status
	}

	func setStatus(_ status: Int) { movieStatus = status }
	func cancelNext(_ routes: Set<String>) { cancelledRoutes = routes }
	func suspendNext(_ gate: AsyncStream<CheckedContinuation<Void, Never>>.Continuation, route: String = "9") {
		pausedRoute = route
		pause = gate
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(request.httpMethod == "GET")
		let route = url.lastPathComponent
		if route == "status" { return try await Probe().send(request) }
		requests.append(route)
		if cancelledRoutes.remove(route) != nil { throw URLError(.cancelled) }
		var status = 200
		let body: String
		switch route {
		case "9", "10":
			status = movieStatus
			let title = "The Long Journey Across the Northern Sea and Beyond the Last Observatory \(route)"
			body = movieBody ?? """
				{"id":\(route),"title":"\(title)","monitored":true,"hasFile":false,"isAvailable":true,
				 "year":2025,"runtime":112,"certification":"PG","digitalRelease":"2025-02-01T00:00:00Z",
				 "inCinemas":"2024-12-01T00:00:00.000Z","physicalRelease":null}
				"""
		case "credit":
			body = """
				[{"personName":"River","type":"cast","order":3},{"personName":"Moon","order":1,"type":"cast"},
				 {"personName":"Sky","job":"Director","type":"crew"},{"character":"Pilot","type":"cast"},{}]
				"""
		case "moviefile":
			status = filesStatus
			body = filesBody
		case "extrafile":
			if requests.filter({ $0 == route }).count == 1 { throw URLError(.notConnectedToInternet) }
			body = #"[{"movieId":9,"relativePath":"sample.srt"}]"#
		default: throw RadarrError.invalidURL
		}
		if route == pausedRoute, let pause {
			self.pause = nil
			await withCheckedContinuation { continuation in pause.yield(continuation) }
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieDetailTests {
	private func configured(_ transport: DetailTransport) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	@Test(arguments: ["Family Movies", "Cinema 4K"])
	func collectionActionsKeepTheInstallationForIdenticalMovieIDs(_ name: String) async throws {
		let session = try await configured(DetailTransport())
		let covers = try #require(session.covers)
		let detail = MovieDetail(id: 9, session: session, covers: covers, name: name)
		let members = detail.collectionMembers(tmdb: 42)
		#expect(members.name == name)
		#expect(members.tmdb == 42)
	}

	private let replacement = """
		{"id":9,"hasFile":true,"movieFileId":2,"movieFile":{"id":2,"movieId":9,"relativePath":"B.mkv",
		 "dateAdded":"2025-02-01T00:00:00Z"}}
		"""
	private let original = #"[{"id":1,"movieId":9,"relativePath":"A.mkv","dateAdded":"2025-01-01T00:00:00Z"}]"#

	@Test(arguments: [true, false]) func replacementSurvivesFileFailure(_ emptyCache: Bool) async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		await transport.setFiles(emptyCache ? "[]" : original)
		await model.refresh()
		#expect(model.fileSnapshot.present == !emptyCache)
		await transport.setMovie(replacement)
		await transport.setFiles("[]", status: 503)
		await model.refresh()
		#expect(model.files.problem != nil)
		#expect(model.movie.problem == nil)
		#expect(model.fileSnapshot.present == true)
		#expect(model.fileSnapshot.rows?.compactMap(\.relativePath) == ["B.mkv"])
		#expect(!model.fileSnapshot.showingCachedFiles)

		await transport.setStatus(503)
		await model.loadMovie()
		#expect(model.movie.problem != nil)
		#expect(model.files.problem != nil)
		#expect(model.fileSnapshot.showingCachedFiles)
		#expect(model.fileSnapshot.rows?.compactMap(\.relativePath) == ["B.mkv"])
		await transport.setFiles(#"[{"movieId":9,"relativePath":"C.mkv"}]"#)
		await model.files.load()
		#expect(model.movie.problem != nil)
		#expect(model.files.problem == nil)
		#expect(model.fileSnapshot.rows?.compactMap(\.relativePath) == ["C.mkv"])
		await transport.setStatus(200)
		await model.loadMovie()
		#expect(model.movie.problem == nil)
		#expect(model.fileSnapshot.rows?.compactMap(\.relativePath) == ["B.mkv"])
	}

	@Test func deletionSupersedesCachedFileButSecondary404AllowsRetry() async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		await transport.setFiles(original)
		await model.files.load()
		await transport.setFiles("[]", status: 404)
		await model.files.load()
		#expect(model.fileSnapshot.showingCachedFiles)
		#expect(model.fileSnapshot.rows?.first?.relativePath == "A.mkv")
		await model.loadMovie()
		#expect(!model.removed)
		#expect(model.files.problem != nil)
		#expect(model.fileSnapshot.present == false)
		#expect(model.fileSnapshot.rows?.isEmpty == true)
		#expect(!model.fileSnapshot.showingCachedFiles)
		await transport.setFiles("[]")
		await model.files.load()
		#expect(model.files.problem == nil)
		#expect(model.fileSnapshot.present == false)
	}

	@Test(arguments: [true, false]) func olderReadCannotOverrideNewerSnapshot(_ filesFirst: Bool) async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		await transport.setMovie(replacement)
		await transport.setFiles(original)
		let gate = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		await transport.suspendNext(gate.continuation, route: filesFirst ? "moviefile" : "9")
		let old = Task {
			if filesFirst { await model.files.load() } else { await model.loadMovie() }
		}
		var iterator = gate.stream.makeAsyncIterator()
		let resume = await iterator.next()
		if filesFirst { await model.loadMovie() } else { await model.files.load() }
		resume?.resume()
		await old.value
		#expect(model.fileSnapshot.rows?.first?.relativePath == (filesFirst ? "B.mkv" : "A.mkv"))
	}

	@Test func outdatedRefreshCannotSupersedeIndependentRetry() async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		let start = ContinuousClock.now
		await transport.setMovie(replacement)
		await model.loadMovie(started: start)
		await transport.setFiles(original)
		await model.files.load(started: start.advanced(by: .seconds(1)))
		await transport.setFiles("[]")
		await model.files.load(started: start)
		#expect(model.fileSnapshot.rows?.first?.relativePath == "A.mkv")
		await transport.setStatus(404)
		await model.loadMovie(started: start.advanced(by: .seconds(-1)))
		#expect(!model.removed)
	}

	@Test func transportCancellationAllowsIndependentRetries() async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		await transport.cancelNext(["9", "credit"])
		await model.refresh()
		#expect(!model.removed)
		#expect(model.movie.value == nil)
		#expect(model.movie.problem != nil)
		#expect(model.credits.value == nil)
		#expect(model.credits.problem != nil)
		await model.loadMovie()
		#expect(model.movie.value?.summary.id == 9)
		#expect(model.movie.problem == nil)
		#expect(model.credits.problem != nil)
		await model.credits.load()
		#expect(model.credits.value != nil)
		#expect(model.credits.problem == nil)
	}

	@Test func partialCreditsAndMissingFileSurviveExtrasRetry() async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		await model.refresh()
		let movie = try #require(model.movie.value)
		#expect(movie.summary.displayTitle.hasSuffix("Last Observatory 9"))
		#expect(movie.heroFacts == ["2025", "112 min", "PG"])
		#expect(movie.releases.map(\.label) == ["In cinemas", "Digital"])
		#expect(movie.summary.monitored == true)
		#expect(movie.summary.isAvailable == true)
		#expect(model.files.value?.isEmpty == true)
		#expect(model.credits.value?.cast.compactMap(\.personName) == ["Moon", "River"])
		#expect(model.credits.value?.crew.first?.job == "Director")
		#expect(model.extras.problem != nil)
		await model.extras.load()
		#expect(model.extras.problem == nil)
		#expect(model.extras.value?.first?.relativePath == "sample.srt")
		#expect(await transport.requests.sorted() == ["9", "credit", "extrafile", "extrafile", "moviefile"])
	}

	@Test func staleSnapshotUntilRemoval() async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		await model.refresh()
		await transport.setStatus(503)
		await model.loadMovie()
		#expect(model.movie.value != nil)
		#expect(model.movie.problem != nil)
		#expect(!model.removed)
		await transport.setStatus(404)
		await model.refresh()
		#expect(model.removed)
		#expect(model.movie.value == nil)
		#expect(model.credits.value == nil)
		#expect(model.extras.value == nil)
		#expect(model.files.value == nil)
	}

	@Test func lateFailureCannotReplaceNewerResult() async throws {
		let transport = DetailTransport()
		let model = MovieDetail.Model(id: 9, session: try await configured(transport))
		let gate = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		await transport.setStatus(404)
		await transport.suspendNext(gate.continuation)
		let old = Task { await model.loadMovie() }
		var iterator = gate.stream.makeAsyncIterator()
		let resume = await iterator.next()
		await transport.setStatus(200)
		await model.loadMovie()
		resume?.resume()
		await old.value
		#expect(!model.removed)
		#expect(model.movie.value?.summary.id == 9)
	}

	@Test(arguments: [true, false]) func selectionOrGenerationChanged(_ switchedMovie: Bool) async throws {
		let transport = DetailTransport()
		let session = try await configured(transport)
		let first = MovieDetail.Model(id: 9, session: session)
		let gate = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
		await transport.suspendNext(gate.continuation)
		let task = Task { await first.loadMovie() }
		var iterator = gate.stream.makeAsyncIterator()
		let resume = await iterator.next()
		if switchedMovie {
			task.cancel()
			let second = MovieDetail.Model(id: 10, session: session)
			await second.loadMovie()
			#expect(second.movie.value?.summary.id == 10)
		} else {
			session.invalidateForRemoval(removed: true)
		}
		resume?.resume()
		await task.value
		#expect(first.movie.value == nil)
		#expect(first.movie.problem == nil)
	}
}
