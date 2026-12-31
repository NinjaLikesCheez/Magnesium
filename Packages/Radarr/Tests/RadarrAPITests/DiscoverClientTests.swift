import Foundation
import Testing

@testable import RadarrAPI

@Suite struct DiscoverClientTests {
	@Test func exclusionCheckReadsEveryPageAndRejectsShortResults() async throws {
		let spy = Spy { request in
			let url = try #require(request.url)
			#expect(url.path.hasSuffix("/api/v3/exclusions/paged"))
			let page = url.query == "page=1&pageSize=250" ? 1 : 2
			let body = """
				{"page":\(page),"pageSize":1,"totalRecords":2,"records":[{"id":\(page),"tmdbId":\(page + 10)}]}
				"""
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
		let ids = try await client(spy).excludedMovieIDs()
		#expect(ids == [11, 12])
		#expect(await spy.requests.count == 2)
		let short = Spy(Data(#"{"page":1,"pageSize":250,"totalRecords":1,"records":[]}"#.utf8))
		await #expect(throws: RadarrError.invalidResponse) { try await client(short).excludedMovieIDs() }
	}

	@Test func requestsAllSourcesAndUnionsRepeatedIdentities() async throws {
		let spy = Spy(Data("""
			[{"tmdbId":42,"isRecommendation":true,"lists":[3,3]},
			 {"tmdbId":12,"isExisting":true},
			 {"tmdbId":42,"isPopular":true,"isTrending":true,"lists":[5],"isExcluded":true}]
			""".utf8))
		let picks = try await client(spy).discoverMovies()
		let url = try #require(await spy.requests.first?.url)
		#expect(url.path.hasSuffix("/api/v3/importlist/movie"))
		#expect(url.query == "includeRecommendations=true&includeTrending=true&includePopular=true")
		#expect(picks.map(\.id) == [42, 12])
		let first = try #require(picks.first)
		#expect(first.lists == [3, 5])
		#expect(first.recommended && first.popular && first.trending && first.excluded)
		#expect(picks.last?.existing == true)
	}

	@Test func exclusionSendsOnlyReviewedIdentityAndRejectsMismatchedReply() async throws {
		let spy = Spy(Data(#"{"id":9,"tmdbId":99}"#.utf8), status: 201)
		let data = Data(#"{"tmdbId":42,"title":"Harbor","year":2020,"folder":"ignored"}"#.utf8)
		let movie = try JSONDecoder().decode(LookupMovie.self, from: data)
		await #expect(throws: RadarrWriteError.uncertain) { try await client(spy).excludeMovie(movie) }
		let request = try #require(await spy.requests.first)
		#expect(request.url?.path.hasSuffix("/api/v3/exclusions") == true)
		#expect(request.httpMethod == "POST")
		let body = try #require(request.httpBody)
		let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
		#expect(Set(fields.keys) == ["tmdbId", "movieTitle", "movieYear"])
		#expect(fields["tmdbId"] as? Int == 42)
		#expect(fields["movieYear"] as? Int == 2020)
		#expect(fields["movieTitle"] as? String == "Harbor")
	}
}
