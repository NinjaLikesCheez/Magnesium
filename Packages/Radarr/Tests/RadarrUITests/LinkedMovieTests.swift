import Foundation
import MagnesiumModule
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite @MainActor struct LinkedMovieTests {
	private struct Library: RadarrTransport {
		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			if url.lastPathComponent == "status" { return try await Probe().send(request) }
			#expect(url.path == "/movies/api/v3/movie")
			#expect(request.httpMethod == "GET")
			let rows = """
				[{"id":7,"title":"Harbor","tmdbId":42},{"id":42,"title":"Harbor","tmdbId":8},
				 {"id":9,"title":"Harbor"},{"id":10,"title":"Port","tmdbId":42}]
				"""
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(rows.utf8), response)
		}
	}

	@Test func matchesOnlyTMDBAndKeepsAmbiguousMovies() async throws {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: Library())
		let module = RadarrModule(session: session, defaults: .standard)
		#expect(module.mediaDestination(for: .episode(seriesTVDB: 42, season: 1, episode: 1), name: "Test") == nil)
		#expect(module.mediaDestination(for: .movie(tmdb: 0), name: "Test") == nil)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		#expect(module.mediaDestination(for: .movie(tmdb: 42), name: "Test") != nil)
		let candidates = try await session.movieMatches(tmdb: 42)
		#expect(candidates.map(\.id) == [7, 10])
		let single = try await session.movieMatches(tmdb: 8)
		#expect(single.map(\.id) == [42])
		let absent = try await session.movieMatches(tmdb: 9)
		#expect(absent.isEmpty)
	}
}
