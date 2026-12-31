import Foundation
import Testing

@testable import RadarrAPI

struct ProviderClientTests {
	private struct Reply: RadarrTransport {
		let route: String
		let status: Int
		let body: String
		var expected = "********"

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			#expect(url.path == "/movies/api/v3/indexer/" + route)
			#expect(url.query == nil)
			#expect(request.httpMethod == "POST")
			if route == "testall" {
				#expect(request.httpBody == nil)
			} else {
				let data = try #require(request.httpBody)
				let resource = try JSONDecoder().decode(ProviderResource.self, from: data)
				#expect(resource.fields.first?["value"] == .text(expected))
				#expect(resource.fields.last?["value"] == .object(["future": .flag(true)]))
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}

		func client() throws -> RadarrClient {
			let url = try #require(URL(string: "https://server.invalid/movies"))
			return try RadarrClient(baseURL: url, apiKey: { "test" }, transport: self)
		}
	}

	private func draft() throws -> ProviderResource {
		let json = #"""
			{"id":1,"name":"Example","implementation":"Newznab","configContract":"NewznabSettings","fields":[
			{"name":"apiKey","type":"textbox","privacy":"apiKey","value":"********"},
			{"name":"categories","type":"select","selectOptionsProviderAction":"newznabCategories","value":[]},
			{"name":"other","type":"future","value":{"future":true}}]}
			"""#
		return try JSONDecoder().decode(ProviderResource.self, from: Data(json.utf8))
	}

	// v6.4.4.10685: literal or JSON-encoded empty object. v7.1.2.11103: NoContent.
	@Test(arguments: ["{}", "\"{}\""])
	func radarr6TestResponse(_ body: String) async throws {
		try await Reply(route: "test", status: 200, body: body).client().testProvider(draft(), kind: .indexer)
	}

	@Test func radarr7NoContentAndClearedCredential() async throws {
		var item = try draft()
		item.set("apiKey", .text(""))
		try await Reply(route: "test", status: 204, body: "", expected: "").client().testProvider(item, kind: .indexer)
	}

	@Test func rejectsAmbiguousAndInvalidReplies() async throws {
		let item = try draft()
		await #expect(throws: RadarrWriteError.uncertain) {
			try await Reply(route: "test", status: 202, body: "{}").client().testProvider(item, kind: .indexer)
		}
		await #expect(throws: RadarrError.validation) {
			try await Reply(route: "test", status: 400, body: "private").client().testProvider(item, kind: .indexer)
		}
	}

	@Test func mixedResultsAndOptions() async throws {
		let body = #"[{"id":1,"isValid":true},{"id":2,"isValid":false,"validationFailures":[{"message":"private"}]}]"#
		let results = try await Reply(route: "testall", status: 400, body: body).client().testAllProviders(.indexer)
		#expect(results.map(\.isValid) == [true, false])
		#expect(!String(reflecting: results).contains("private"))
		let reply = Reply(route: "action/newznabCategories", status: 200,
			body: #"{"options":[{"value":2000,"name":"Film"}]}"#)
		let options = try await reply.client().providerCategories(draft(), kind: .indexer)
		#expect(options.first?["value"] == .integer(2000))
	}
}
