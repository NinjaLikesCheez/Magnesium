import Foundation
import SonarrAPI
import Testing

@Test func delayProfilesProtectFallbackAndOrder() async throws {
	var first = DelayRule()
	first.id = 1
	#expect(first.problem(in: []) == nil)
	var second = DelayRule()
	second.tags = [3]
	second.id = 2
	var third = second
	third.id = 3
	#expect(third.problem(in: [second]) != nil)
	third.tags = [4]
	third.enableUsenet = false
	#expect(third.problem(in: [second]) != nil)
	third.preferredProtocol = "torrent"
	third.torrentDelay = -1
	#expect(third.problem(in: [second]) != nil)
	third.torrentDelay = 1
	#expect(third.problem(in: [second]) == nil)
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(request.httpMethod == "PUT")
			#expect(url.path == "/api/v3/delayprofile/reorder/3")
			#expect(url.query == "after=2")
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data("[]".utf8), response)
		})
	await #expect(throws: Failure.invalidResponse) { try await client.reorderDelay(1, after: nil) }
	try await client.reorderDelay(3, after: 2)
}
