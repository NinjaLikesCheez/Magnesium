import Foundation
import Testing

@testable import RadarrAPI

@Suite struct CollectionClientTests {
	@Test func singlePolicyIncludesBothIdentitiesAndOnlyWritableFields() async throws {
		let json = #"{"id":7,"tmdbId":42,"title":"Harbor","movies":null}"#
		let spy = Spy(Data(json.utf8), status: 202)
		let item = try JSONDecoder().decode(MovieCollection.self, from: Data(json.utf8))
		let changes = CollectionChanges(monitored: true, searchOnAdd: false, qualityProfileId: 2,
			rootFolderPath: "/Films", minimumAvailability: .released, tags: [8, 3])
		try await client(spy).updateCollections([item], changes: changes)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "PUT")
		#expect(request.url?.path.hasSuffix("/collection/7") == true)
		let data = try #require(request.httpBody)
		let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(body["id"] as? Int == 7)
		#expect(body["tmdbId"] as? Int == 42)
		#expect(body["tags"] as? [Int] == [3, 8])
		#expect(body["searchOnAdd"] as? Bool == false)
		#expect(body.count == 8)
	}

	@Test(arguments: [200, 202])
	func bulkOmitsUnchangedFieldsAndRejectsTags(_ status: Int) async throws {
		let spy = Spy { request in
			let url = try #require(request.url)
			let code = request.httpMethod == "PUT" ? status : 200
			let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
			return (Data(#"[{"id":9,"tmdbId":12},{"id":7,"tmdbId":42}]"#.utf8), response)
		}
		let api = try client(spy)
		let items = try await api.collections()
		await #expect(throws: RadarrError.validation) { try await api.updateCollections(items, changes: .init(tags: [])) }
		try await api.updateCollections(items, changes: .init(monitored: false, monitorMovies: true))
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["GET", "PUT"])
		#expect(requests.allSatisfy { $0.url?.path.hasSuffix("/api/v3/collection") == true })
		let data = try #require(requests.last?.httpBody)
		let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(body["collectionIds"] as? [Int] == [7, 9])
		#expect(body["monitorMovies"] as? Bool == true)
		#expect(body["monitored"] as? Bool == false)
		#expect(body.count == 3)
	}

	@Test(arguments: [201, 202, 204, 404])
	func unexpectedStatusOrPartialArrayIsUncertainWithoutReplay(_ status: Int) async throws {
		let records = #"[{"id":9,"tmdbId":12},{"id":7,"tmdbId":42}]"#
		let items = try JSONDecoder().decode([MovieCollection].self, from: Data(records.utf8))
		let reply = status == 202 ? #"[{"id":9,"tmdbId":12}]"# : records
		let spy = Spy(Data(reply.utf8), status: status)
		await #expect(throws: RadarrWriteError.uncertain) {
			try await client(spy).updateCollections(items, changes: .init(monitored: false))
		}
		#expect(await spy.requests.map(\.httpMethod) == ["PUT"])
	}

	@Test func refreshAllIsNotAMovieSearch() async throws {
		let spy = Spy(Data(#"{"id":8,"name":"RefreshCollections","status":"queued"}"#.utf8), status: 201)
		let job = try await client(spy).submit(.refreshCollections)
		#expect(job.id == 8)
		let data = try #require(await spy.requests.first?.httpBody)
		let body = try JSONDecoder().decode([String: String].self, from: data)
		#expect(body == ["name": "RefreshCollections"])
	}
}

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
