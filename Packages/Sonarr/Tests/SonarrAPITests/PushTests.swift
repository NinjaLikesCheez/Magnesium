import Foundation
import SonarrAPI
import Synchronization
import Testing

@Test(arguments: [true, false]) func previewAndExplicitPush(timeout: Bool) async throws {
	let writes = Mutex(0)
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			if request.httpMethod == "GET" {
				#expect(url.path == "/api/v3/parse")
				#expect(url.query?.contains("path=") == true)
				#expect(url.query?.contains("private") == false)
				return (Data("{}".utf8), response)
			}
			writes.withLock { $0 += 1 }
			#expect(url.path == "/api/v3/release/push")
			#expect(request.httpMethod == "POST")
			if timeout { throw URLError(.timedOut) }
			return (Data(#"[{"approved":false,"rejected":true,"rejections":["private"]}]"#.utf8), response)
		})
	var draft = ExternalRelease()
	draft.path = "/server/unknown.mkv"
	draft.link = "https://example.invalid/private"
	let preview = try await client.parseRelease(draft)
	#expect(preview.series == nil)
	await #expect(throws: Failure.invalidResponse) { try await client.pushRelease(draft) }
	#expect(writes.withLock { $0 } == 0)
	draft.title = "Unknown"
	if timeout {
		await #expect(throws: Failure.invalidResponse) { try await client.pushRelease(draft) }
	} else {
		let result = try await client.pushRelease(draft)
		#expect(result == .rejected)
	}
	#expect(writes.withLock { $0 } == 1)
}
