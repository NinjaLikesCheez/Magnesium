import Foundation
import SonarrAPI
import Synchronization
import Testing

@Test(arguments: ["stable", "preview", "missing", "html", "mismatch"])
func previewContracts(mode: String) async throws {
	let calls = Mutex<[String]>([])
	let client = try Client(
		address: "https://example.invalid/path", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			calls.withLock { $0.append(url.path) }
			#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "test")
			if request.httpMethod != "GET" { throw URLError(.timedOut) }
			let preview = url.path.contains("/v5/")
			let status = preview && mode == "missing" ? 404 : 200
			let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
			let stable = mode == "stable" || (preview && mode == "mismatch")
			var body =
				stable ? #"{"appName":"Sonarr","version":"4.0.20.3014"}"# : #"{"appName":"Sonarr","version":"5.0.0.3190"}"#
			if preview && mode == "html" { body = "<html>Login</html>" }
			if url.lastPathComponent == "series" { body = "[]" }
			return (Data(body.utf8), response)
		})
	let result = try await client.compatibility()
	if mode == "stable" {
		#expect(result == .stable)
		#expect(calls.withLock { $0 } == ["/path/api/v3/system/status"])
	} else {
		#expect(result == (mode == "preview" ? .previewReads : .compatibilityOnly))
	}
	await #expect(throws: Failure.timeout) { try await client.submit(.checkHealth) }
	#expect(calls.withLock { $0.filter { $0.hasSuffix("/command") } } == ["/path/api/v3/command"])
}
