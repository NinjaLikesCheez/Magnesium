import Foundation
import Testing

@testable import TautulliAPI

@Suite @MainActor
struct EndpointIdentityTests {
	private func client(_ payload: String, instance: String? = nil) throws -> TautulliClient {
		let endpoint = try Connection(
			address: "https://local.invalid/proxy", apiKey: String(repeating: "a", count: 32),
			headers: ["X-Local": "example"])
		return TautulliClient(connection: endpoint) { request in
			let url = try #require(request.url)
			#expect(url.path == "/proxy/api/v2")
			#expect(url.query == "cmd=get_server_identity")
			#expect(request.value(forHTTPHeaderField: "X-Api-Key") != nil)
			#expect(request.value(forHTTPHeaderField: "X-Local") != nil)
			let headers = instance.map { ["X-Magnesium-Tautulli-ID": $0] }
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
			let body = #"{"response":{"result":"success","data":\#(payload)}}"#
			return (Data(body.utf8), response)
		}
	}

	@Test func samePlexIsNotSameTautulli() async throws {
		let payload = #"{"machine_identifier":"shared"}"#
		let first = try await client(payload, instance: UUID().uuidString).pairingIdentity()
		let second = try await client(payload, instance: UUID().uuidString).pairingIdentity()
		#expect(first != second)
		for value: String? in [nil, "unverified"] {
			let endpoint = try client(payload, instance: value)
			await #expect(throws: TautulliError.malformed) { _ = try await endpoint.pairingIdentity() }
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
