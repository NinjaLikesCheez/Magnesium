import Foundation
import Testing

@testable import TautulliAPI

@Suite @MainActor
struct EndpointIdentityTests {
	private func client(_ payload: String) throws -> TautulliClient {
		let endpoint = try Connection(
			address: "https://local.invalid/proxy", apiKey: String(repeating: "a", count: 32),
			headers: ["X-Local": "example"])
		return TautulliClient(connection: endpoint) { request in
			let url = try #require(request.url)
			#expect(url.path == "/proxy/api/v2")
			#expect(url.query == "cmd=get_server_identity")
			#expect(request.value(forHTTPHeaderField: "X-Api-Key") != nil)
			#expect(request.value(forHTTPHeaderField: "X-Local") != nil)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let body = #"{"response":{"result":"success","data":\#(payload)}}"#
			return (Data(body.utf8), response)
		}
	}

	@Test func readsMachineIdentity() async throws {
		let value = try await client(#"{"machine_identifier":"example"}"#).endpointIdentity()
		#expect(value == "example")
	}

	@Test(arguments: ["{}", #"{"machineIdentifier":" "}"#, #"{"machineIdentifier":"a","machine_identifier":"b"}"#])
	func rejectsInvalidIdentity(_ payload: String) async throws {
		let api = try client(payload)
		await #expect(throws: TautulliError.malformed) { _ = try await api.endpointIdentity() }
	}
}
