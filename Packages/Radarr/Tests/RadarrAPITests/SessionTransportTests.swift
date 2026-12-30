import Foundation
import Testing

@testable import RadarrAPI

private final class StreamFixture: URLProtocol, @unchecked Sendable {
	override static func canInit(with request: URLRequest) -> Bool { true }
	override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func stopLoading() {}

	override func startLoading() {
		guard let url = request.url,
			let response = HTTPURLResponse(
				url: url, statusCode: 200, httpVersion: nil,
				headerFields: url.lastPathComponent == "declared" ? ["Content-Length": "5"] : [:])
		else {
			client?.urlProtocol(self, didFailWithError: URLError(.badURL))
			return
		}
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: Data([1, 2]))
		client?.urlProtocol(self, didLoad: Data([3, 4]))
		client?.urlProtocolDidFinishLoading(self)
	}
}

struct SessionTransportTests {
	@Test(arguments: ["unknown", "exact", "overflow", "declared"])
	func boundsProductionByteStream(_ scenario: String) async throws {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [StreamFixture.self]
		let session = URLSession(configuration: configuration)
		defer { session.invalidateAndCancel() }
		let transport = SessionTransport(session: session)
		let url = try #require(URL(string: "https://example.invalid/\(scenario)"))
		let request = URLRequest(url: url)
		if scenario == "unknown" || scenario == "exact" {
			let (bytes, response) = try await transport.send(request, limit: scenario == "exact" ? 4 : 5)
			#expect(response.expectedContentLength == -1)
			#expect(bytes == Data([1, 2, 3, 4]))
		} else {
			await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
				try await transport.send(request, limit: scenario == "overflow" ? 3 : 4)
			}
		}
	}
}
