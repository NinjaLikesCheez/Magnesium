import Foundation
import Testing

@testable import TautulliAPI

@Suite struct ClientTests {
	private func fixture() throws -> Connection {
		try Connection(address: "https://example.invalid/a%20b/proxy/", apiKey: "synthetic", headers: ["X-Proxy": "demo"])
	}

	@Test func scopedRequestsAndOptionalStatus() async throws {
		let connection = try fixture()
		#expect(!String(reflecting: connection).contains("synthetic"))
		let client = TautulliClient(connection: connection) { request in
			let url = try #require(request.url)
			#expect(url.path(percentEncoded: true) == "/a%20b/proxy/api/v2")
			#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
			#expect(request.value(forHTTPHeaderField: "X-Proxy") == "demo")
			#expect(!url.absoluteString.contains("synthetic"))
			if url.query == "cmd=server_status" { throw TautulliError.rejected }
			#expect(url.query == "cmd=get_activity")
			let body = #"{"response":{"result":"success","data":{"sessions":[]}}}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
		let activity = try await client.activity()
		#expect(activity.sessions.isEmpty)
	}

	@Test func rejectsUnsafeInput() throws {
		for address in ["https://user@example.invalid", "https://example.invalid/?key=1", "file:///tmp"] {
			#expect(throws: TautulliError.invalidConnection) { _ = try Connection(address: address, apiKey: "demo") }
		}
		for name in ["Host", "X-API-Key", "X-Example\n"] {
			#expect(throws: TautulliError.invalidConnection) {
				_ = try Connection(address: "https://example.invalid", apiKey: "demo", headers: [name: "demo"])
			}
		}
	}

	@Test func errorsDoNotExposeResponses() async throws {
		let samples: [(Int, String, TautulliError)] = [
			(200, #"{"response":{"result":"error","message":"private","data":null}}"#, .rejected),
			(200, "<html>private</html>", .proxy), (302, "private", .http(302)), (401, "private", .http(401)),
			(200, #"{"response":{"result":"success","data":{"connected":false}}}"#, .plexOffline),
		]
		for (status, body, expected) in samples {
			let client = TautulliClient(connection: try fixture()) { request in
				let url = try #require(request.url)
				let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
				return (Data(body.utf8), response)
			}
			await #expect(throws: expected) { _ = try await client.activity() }
		}
		let cancelled = TautulliClient(connection: try fixture()) { _ in throw URLError(.cancelled) }
		await #expect(throws: CancellationError.self) { _ = try await cancelled.activity() }
	}
}
