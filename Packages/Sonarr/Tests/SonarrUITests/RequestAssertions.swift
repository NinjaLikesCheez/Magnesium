import Foundation
import SonarrAPI
import Testing

func checkingQuery(_ expected: [String: String], response: String = "[]") throws -> Client {
	try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
			#expect(items.count == expected.count)
			for (name, value) in expected {
				#expect(items.contains(URLQueryItem(name: name, value: value)))
			}
			let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(response.utf8), http)
		})
}
