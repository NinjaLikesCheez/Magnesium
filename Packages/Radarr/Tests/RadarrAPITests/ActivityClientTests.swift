import Foundation
import Testing

@testable import RadarrAPI

@Suite struct BlocklistClientTests {
	@Test func globalAndMovieReadsUseDifferentEnvelopes() async throws {
		let item = #"{"id":91,"movieId":7,"sourceTitle":"Dawn","message":"Failed","indexer":"Atlas"}"#
		let page = """
			{"page":1,"pageSize":50,"totalRecords":1,"records":[\(item)]}
			"""
		let spy = Spy(Data(page.utf8))
		let rows = try await client(spy).blocklist()
		#expect(rows.first?.message == "Failed")
		#expect(rows.first?.indexer == "Atlas")
		#expect(await spy.requests.first?.url?.query == "sortKey=date&sortDirection=descending&page=1&pageSize=50")
		let scoped = Spy(Data("[\(item)]".utf8))
		let api = try client(scoped)
		let movie = try await api.blocklist(movieID: 7)
		#expect(movie == rows)
		let url = try #require(await scoped.requests.first?.url)
		#expect(url.path.hasSuffix("/api/v3/blocklist/movie"))
		#expect(url.query == "movieId=7")
		await #expect(throws: RadarrError.invalidResponse) { try await api.blocklist(movieID: 8) }
	}

	@Test func deletesOnlyReviewedIDs() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		try await api.removeBlocklistEntry(7)
		try await api.removeBlocklistEntries([9, 3])
		await #expect(throws: RadarrError.validation) { try await api.removeBlocklistEntries([]) }
		await #expect(throws: RadarrError.validation) { try await api.removeBlocklistEntry(-1) }
		let requests = await spy.requests
		try #require(requests.count == 2)
		#expect(requests.allSatisfy { $0.httpMethod == "DELETE" })
		#expect(requests[0].url?.path.hasSuffix("/api/v3/blocklist/7") == true)
		#expect(requests[0].httpBody == nil)
		#expect(requests[1].url?.path.hasSuffix("/api/v3/blocklist/bulk") == true)
		let body = try #require(requests[1].httpBody)
		#expect(try JSONDecoder().decode([String: [Int]].self, from: body) == ["ids": [3, 9]])
		let pending = try client(Spy(Data(), status: 202))
		await #expect(throws: RadarrWriteError.uncertain) { try await pending.removeBlocklistEntries([1]) }
	}
}

@Suite struct HistoryClientTests {
	@Test func pagesBothScopesWithMovieContext() async throws {
		let body = """
			{"page":2,"pageSize":3,"totalRecords":4,"records":[
			{"id":91,"movieId":7,"eventType":"movieFileDeleted","data":{"reason":"Upgrade","other":null}}]}
			"""
		let spy = Spy(Data(body.utf8))
		let api = try client(spy)
		for scope: Int? in [nil, 7] {
			let result = try await api.history(page: 2, pageSize: 3, movieID: scope)
			#expect(result.records.first?.data?.reason == "Upgrade")
			let request = try #require(await spy.requests.last)
			#expect(request.httpMethod == "GET")
			#expect(request.url?.path.hasSuffix("/api/v3/history") == true)
			let query = "includeMovie=true&sortKey=date&sortDirection=descending"
			#expect(request.url?.query == query + (scope == nil ? "" : "&movieIds=7") + "&page=2&pageSize=3")
		}
		await #expect(throws: RadarrError.invalidResponse) { try await api.history(page: 2, pageSize: 3, movieID: 8) }
	}

	@Test func failurePostsHistoryIDOnlyAndRequiresAcknowledgement() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		try await api.markFailed(historyID: 91)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "POST")
		#expect(request.url?.path.hasSuffix("/api/v3/history/failed/91") == true)
		#expect(request.url?.query == nil)
		#expect(request.httpBody == nil)
		for invalid in [0, -1, Int.max] {
			await #expect(throws: RadarrError.validation) { try await api.markFailed(historyID: invalid) }
		}
		#expect(await spy.requests.count == 1)
		for invalid in [Spy(Data("{}".utf8), status: 202), Spy(Data("[]".utf8)), Spy(Data("{\"error\":1}".utf8))] {
			await #expect(throws: RadarrWriteError.uncertain) { try await client(invalid).markFailed(historyID: 91) }
			#expect(await invalid.requests.count == 1)
		}
	}
}

@Suite struct QueueActionClientTests {
	@Test func queueOnlyNeverInheritsClientDeletionOrRedownload() async throws {
		let spy = Spy(Data())
		try await client(spy).applyQueueAction(.remove(.init()), ids: [7])
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "DELETE")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/queue/7") == true)
		#expect(request.httpBody == nil)
		#expect(request.url?.query == "removeFromClient=false&blocklist=false&skipRedownload=true&changeCategory=false")
	}

	@Test func bulkAndIndividualUseOnlyQueueIDsAndExplicitChoices() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		try await api.applyQueueAction(.grab, ids: [8])
		try await api.applyQueueAction(.grab, ids: [8, 3])
		try await api.applyQueueAction(.remove(.init(client: .category, block: .replace)), ids: [8, 3])
		try await api.applyQueueAction(.remove(.init(client: .delete, block: .block)), ids: [8, 3])
		let requests = await spy.requests
		try #require(requests.count == 4)
		#expect(requests.map(\.httpMethod) == ["POST", "POST", "DELETE", "DELETE"])
		#expect(requests[0].url?.path.hasSuffix("/queue/grab/8") == true)
		#expect(requests[0].httpBody == nil)
		#expect(requests[1].url?.path.hasSuffix("/queue/grab/bulk") == true)
		#expect(requests[1].url?.query == nil)
		for request in requests.dropFirst() {
			#expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
			let body = try JSONDecoder().decode([String: [Int]].self, from: #require(request.httpBody))
			#expect(body == ["ids": [3, 8]])
		}
		#expect(requests[2].url?.path.hasSuffix("/queue/bulk") == true)
		#expect(requests[2].url?.query == "removeFromClient=false&blocklist=true&skipRedownload=false&changeCategory=true")
		#expect(requests[3].url?.query == "removeFromClient=true&blocklist=true&skipRedownload=true&changeCategory=false")
	}

	@Test func rejectsInvalidIDsAndDoesNotReplayUncertainReplies() async throws {
		let spy = Spy(Data("{}".utf8), status: 202)
		let api = try client(spy)
		for ids: Set<Int> in [[], [0], [1, -2], [Int.max]] {
			await #expect(throws: RadarrError.validation) { try await api.applyQueueAction(.grab, ids: ids) }
		}
		await #expect(throws: RadarrWriteError.uncertain) { try await api.applyQueueAction(.grab, ids: [2]) }
		#expect(await spy.requests.count == 1)
	}
}

@Suite struct CommandClientTests {
	@Test func submitsOnlyExplicitSelectionAndReadsByID() async throws {
		let body = #"{"name":"MoviesSearch","id":42,"status":"queued","body":{"movieIds":[9,3]}}"#
		let spy = Spy(Data(body.utf8), status: 201)
		let api = try client(spy)
		let command = try await api.submit(.moviesSearch([9, 3]))
		#expect(command.status == .queued)
		#expect(try await api.command(command.id, matching: .moviesSearch([3, 9])) == command)
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["POST", "GET"])
		let post = try #require(requests.first)
		#expect(post.url?.path.hasSuffix("/radarr/api/v3/command") == true)
		#expect(post.url?.query == nil)
		#expect(post.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
		#expect(post.value(forHTTPHeaderField: "Content-Type") == "application/json")
		let payload = try JSONSerialization.jsonObject(with: #require(post.httpBody)) as? NSDictionary
		#expect(payload == ["name": "MoviesSearch", "movieIds": [3, 9]] as NSDictionary)
		#expect(requests.last?.url?.path.hasSuffix("/command/42") == true)
		#expect(requests.last?.httpBody == nil)
	}

	@Test func noInvalidSelectionOrUntrustedRouteLeavesClient() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		for ids: Set<Int> in [[], [0], [-1, 2], [Int.max]] {
			await #expect(throws: RadarrError.validation) { try await api.submit(.moviesSearch(ids)) }
		}
		await #expect(throws: RadarrError.invalidURL) { try await api.delete("../command/7") }
		await #expect(throws: RadarrError.invalidURL) {
			try await api.delete("movie/1", query: [URLQueryItem(name: "ApiKey", value: "fake")])
		}
		#expect(await spy.requests.isEmpty)
	}

	@Test(arguments: [201, 302, 404, 408, 500, 503])
	func ambiguousPostIsNeverRetried(_ status: Int) async throws {
		let spy = Spy(Data(#"{"id":42,"name":"Other","status":"queued","message":"private"}"#.utf8), status: status)
		let api = try client(spy)
		await #expect(throws: RadarrWriteError.uncertain) { try await api.submit(.moviesSearch([3])) }
		#expect(await spy.requests.count == 1)
	}

	@Test func globalScopesAreExplicitAndOmitIDs() async throws {
		let scopes: [(CommandRequest, String)] = [
			(.missingMoviesSearch, "MissingMoviesSearch"), (.cutoffUnmetMoviesSearch, "CutoffUnmetMoviesSearch"),
		]
		for (scope, name) in scopes {
			let spy = Spy(Data(#"{"id":2,"name":"\#(name)","status":"started"}"#.utf8), status: 201)
			let api = try client(spy)
			let running = try await api.submit(scope)
			await #expect(throws: RadarrError.validation) { try await api.cancel(running) }
			let calls = await spy.requests
			#expect(calls.count == 1)
			let data = try #require(calls.first?.httpBody)
			#expect(try JSONDecoder().decode([String: String].self, from: data) == ["name": name])
		}
	}

	@Test func mismatchedIDOrSelectionCannotAuthorizeCancellation() async throws {
		let body = #"{"name":"MoviesSearch","id":42,"status":"queued","body":{"movieIds":[9]}}"#
		let spy = Spy(Data(body.utf8))
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidResponse) { try await api.command(7, matching: .moviesSearch([9])) }
		await #expect(throws: RadarrWriteError.uncertain) { try await api.submit(.moviesSearch([3])) }
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "POST"])
	}

	@Test(arguments: [201, 202, 204])
	func unexpectedDeleteSuccessCannotConfirmCancellation(_ status: Int) async throws {
		let body = #"{"name":"MissingMoviesSearch","id":7,"status":"queued"}"#
		let spy = Spy { request in
			let url = try #require(request.url)
			let deleting = request.httpMethod == "DELETE"
			let response = try #require(
				HTTPURLResponse(url: url, statusCode: deleting ? status : 200, httpVersion: nil, headerFields: nil))
			return (deleting ? Data() : Data(body.utf8), response)
		}
		let api = try client(spy)
		let queued = try await api.command(7, matching: .missingMoviesSearch)
		await #expect(throws: RadarrWriteError.uncertain) { try await api.cancel(queued) }
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "DELETE"])
	}

	@Test func typedUpdateAndEmptyDelete() async throws {
		let spy = Spy(Data(#"{"id":2}"#.utf8))
		let api = try client(spy)
		let updated: [String: Int] = try await api.put("movie/2", body: ["id": 2])
		#expect(updated == ["id": 2])
		#expect(await spy.requests.first?.httpMethod == "PUT")
		let empty = Spy(Data(), status: 204)
		try await client(empty).delete("movie/2")
		#expect(await empty.requests.first?.httpMethod == "DELETE")
		#expect(await empty.requests.first?.httpBody == nil)
	}
}
