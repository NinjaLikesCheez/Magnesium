import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor LookupTransport: RadarrTransport {
	private(set) var requests = 0
	private var library: String? = "[]"
	private var beforeReply: (@MainActor @Sendable () async -> Void)?

	func setLibrary(_ body: String?) { library = body }
	func delayNext(_ work: @escaping @MainActor @Sendable () async -> Void) { beforeReply = work }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		requests += 1
		let work = beforeReply
		beforeReply = nil
		await work?()
		let body: String
		switch url.lastPathComponent {
		case "lookup":
			if url.query == "term=failure" { throw URLError(.timedOut) }
			body = url.query == "term=new" ? #"[{"tmdbId":5}]"# : #"[{"id":0,"tmdbId":42,"title":"Harbor"}]"#
		case "movie":
			#expect(url.query == "tmdbId=42")
			guard let library else { throw URLError(.timedOut) }
			body = library
		default: throw RadarrError.invalidURL
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieLookupTests {
	private let transport = LookupTransport()

	private func makeModel(pause: @escaping @MainActor () async throws -> Void = {}) async throws -> MovieLookup.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return MovieLookup.Model(session: session, pause: pause)
	}

	@Test func invalidatedDebounceAndMalformedIDNeverReachServer() async throws {
		var pauses = 0
		var clear: (() -> Void)?
		let model = try await makeModel {
			pauses += 1
			clear?()
		}
		clear = { [weak model] in model?.text = "" }
		model.text = "old"
		await model.run(model.request)
		#expect(pauses == 1)
		#expect(model.request == nil)
		model.scope = .tmdb
		model.text = "42"
		await model.run(model.request)
		#expect(pauses == 2)
		model.text = "-1"
		#expect(model.request == nil)
		#expect(await transport.requests == 0)
	}

	@Test(arguments: ["old", "failure"])
	func newerResultsSurviveLateSuccessOrError(_ term: String) async throws {
		let model = try await makeModel()
		model.text = term
		await transport.delayNext { @MainActor in
			model.text = "new"
			await model.run(model.request)
		}
		await model.run(model.request)
		#expect(model.results?.map(\.tmdbId) == [5])
		#expect(model.problem == nil)
	}

	@Test func selectionRechecksForConcurrentAddAndUsesLibraryID() async throws {
		let model = try await makeModel()
		model.text = "Harbor"
		await model.run(model.request)
		let movie = try #require(model.results?.first)
		model.select(movie)
		await model.run(model.request)
		#expect(model.destination == .preview(movie))
		model.destination = nil
		await transport.setLibrary(#"[{"tmdbId":42,"id":27}]"#)
		model.select(movie)
		await model.run(model.request)
		#expect(model.destination == .detail(27))
	}

	@Test func failedMembershipCheckRetriesWithoutAssumingAbsence() async throws {
		let model = try await makeModel()
		model.text = "Harbor"
		await model.run(model.request)
		let movie = try #require(model.results?.first)
		await transport.setLibrary(nil)
		model.select(movie)
		await model.run(model.request)
		#expect(model.destination == nil)
		#expect(model.problem == .offline)
		await transport.setLibrary("[]")
		model.retry()
		await model.run(model.request)
		#expect(model.destination == .preview(movie))
		#expect(await transport.requests == 3)
	}

	@Test(arguments: [true, false]) func staleSelectionCannotNavigate(replaceSession: Bool) async throws {
		let model = try await makeModel()
		model.text = "Harbor"
		await model.run(model.request)
		let movie = try #require(model.results?.first)
		model.select(movie)
		await transport.delayNext { @MainActor in
			if replaceSession { model.session.invalidateForRemoval(removed: true) } else { model.text = "" }
		}
		await model.run(model.request)
		#expect(model.destination == nil)
		#expect(model.problem == nil)
	}

	@Test func onlyPublicArtworkIsEligibleAndMissingArtIsOptional() throws {
		let data = Data("""
			[{"tmdbId":1},{"tmdbId":2,"remotePoster":"https://images.invalid/a?apikey=private",
			  "images":[{"coverType":"poster","url":"/MediaCover/1/poster.jpg"},
			            {"coverType":"fanart","url":"https://images.invalid/back.jpg"}]},
			 {"tmdbId":3,"images":[{"coverType":"poster","remoteUrl":"https://images.invalid/poster.jpg"}]}]
			""".utf8)
		let movies = try JSONDecoder().decode([LookupMovie].self, from: data)
		#expect(movies[0].poster == nil)
		#expect(movies[0].fanart == nil)
		#expect(movies[1].poster == nil)
		#expect(movies[1].fanart?.lastPathComponent == "back.jpg")
		#expect(movies[2].poster?.lastPathComponent == "poster.jpg")
	}

	@Test func remakeRowsKeepYearAndOnlyDistinctOriginalTitles() throws {
		let data = Data("""
			[{"tmdbId":1,"title":"Harbor","originalTitle":"Port","year":1984},
			 {"tmdbId":2,"title":"Harbor","originalTitle":"Harbor","year":2025}]
			""".utf8)
		let movies = try JSONDecoder().decode([LookupMovie].self, from: data)
		#expect(movies.map(\.displayTitle) == ["Harbor", "Harbor"])
		#expect(movies.map(\.displayYear) == ["1984", "2025"])
		#expect(movies.map(\.distinctOriginal) == ["Port", nil])
	}
}
