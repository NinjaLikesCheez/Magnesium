import Foundation
import Testing

@testable import RadarrAPI

@Suite struct BulkMovieEditClientTests {
	@Test(arguments: [200, 202, 201, 204, 404], [true, false])
	func editorRequiresResourceArrayAndKnownStatus(_ status: Int, _ array: Bool) async throws {
		let movie = """
			{"id":1,"tmdbId":42,"monitored":false,"qualityProfileId":1,"minimumAvailability":"released",
			 "tags":[],"rootFolderPath":"/Films","path":"/Films/Harbor"}
			"""
		let spy = Spy { request in
			let url = try #require(request.url)
			let body: String
			switch url.lastPathComponent {
			case "movie": body = "[\(movie)]"
			case "qualityprofile": body = #"[{"id":1,"name":"HD"}]"#
			case "rootfolder": body = #"[{"id":1,"path":"/Films","accessible":true}]"#
			case "tag": body = "[]"
			case "editor":
				let reply = #"{"id":1,"tmdbId":42,"monitored":true}"#
				body = array ? "[\(reply)]" : reply
			default: throw URLError(.unsupportedURL)
			}
			let code = request.httpMethod == "PUT" ? status : 200
			let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
		let api = try client(spy)
		let summary = try JSONDecoder().decode(MovieSummary.self, from: Data(movie.utf8))
		let context = try await api.bulkMovies([1: summary], generation: UUID(), moving: false)
		var draft = BulkMovieEdit.Draft()
		draft.monitored = true
		let review = try context.review(draft)
		if array, status == 200 || status == 202 {
			try await api.saveBulk(review)
		} else {
			await #expect(throws: RadarrWriteError.uncertain) { try await api.saveBulk(review) }
		}
		let writes = await spy.requests.filter { $0.httpMethod != "GET" }
		#expect(writes.map(\.httpMethod) == ["PUT"])
		#expect(writes.first?.url?.path.hasSuffix("/api/v3/movie/editor") == true)
	}
}
