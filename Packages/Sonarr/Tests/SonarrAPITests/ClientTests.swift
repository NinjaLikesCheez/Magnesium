import Foundation
import Synchronization
import Testing

@testable import SonarrAPI

private let address = "https://example.invalid/proxy/tv"
private func stub(_ code: Int, _ value: String) throws -> Client {
	try Client(
		address: address, key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
			return (Data(value.utf8), response)
		})
}
@Test func scopedRequest() async throws {
	let secret = UUID().uuidString
	let client = try Client(
		address: address, key: { secret },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.absoluteString == address + "/api/v3/episode?episodeIds=1&episodeIds=2")
			#expect(request.value(forHTTPHeaderField: "X-Api-Key") == secret)
			return (Data(), try #require(HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)))
		})
	let data = try await client.bytes(.getEpisode(episodeIds: [1, 2]))
	#expect(data.isEmpty)
	#expect(throws: Failure.address) { try Client(address: "https://user@example.invalid", key: { secret }) }
}
@Test func statusFailures() async throws {
	for (code, value, failure) in [
		(200, "<html>", Failure.login), (401, "", .key), (302, "", .redirect), (404, "", .path),
		(200, #"{"appName":"Other","version":"4.0"}"#, .unsupported),
	] {
		await #expect(throws: failure) { try await stub(code, value).probe() }
	}
	let status = try await stub(200, #"{"appName":"Sonarr","version":"4.0"}"#).probe()
	#expect(status.supportsLibrary)
	await #expect(throws: Failure.validation([FieldIssue(propertyName: "title", errorCode: nil)])) {
		try await stub(400, #"[{"propertyName":"title"}]"#).send(.getSeries())
	}
}
@Test func noReplay() async throws {
	let calls = Mutex(0)
	let client = try Client(
		address: address, key: { UUID().uuidString },
		transport: { request in
			calls.withLock { $0 += 1 }
			throw URLError(request.httpMethod == "POST" ? .timedOut : .cancelled)
		})
	await #expect(throws: Failure.timeout) { try await client.send(.postCommand(), body: .init(name: "CheckHealth")) }
	#expect(calls.withLock { $0 } == 1)
	await #expect(throws: CancellationError.self) { try await client.probe() }
}
@Test func crossOriginRedirectIsNeverFollowed() throws {
	let url = try #require(URL(string: address))
	let other = try #require(URL(string: "https://other.invalid"))
	let response = try #require(
		HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": other.absoluteString]))
	var next = URLRequest(url: other)
	next.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Key")
	let result = Mutex(false)
	RedirectBlocker().urlSession(
		.shared, task: URLSession.shared.dataTask(with: url),
		willPerformHTTPRedirection: response, newRequest: next
	) { forwarded in
		result.withLock { $0 = forwarded == nil }
	}
	#expect(result.withLock { $0 })
}
