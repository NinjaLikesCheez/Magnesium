import Foundation

extension TautulliClient {
	/// A Plex machine can be monitored by multiple independent Tautulli databases.
	public func pairingIdentity() async throws -> String {
		let (plex, http): (EndpointIdentity, HTTPURLResponse) = try await response("get_server_identity")
		guard http.url?.scheme?.lowercased() == "https",
			let header = http.value(forHTTPHeaderField: "X-Magnesium-Tautulli-ID"),
			let instance = UUID(uuidString: header)
		else { throw TautulliError.malformed }
		return instance.uuidString + ":" + plex.identifier
	}

	/// Compare Plex machine identities, not mutable display names or version strings.
	public func endpointIdentity() async throws -> String {
		let result: EndpointIdentity = try await request("get_server_identity")
		return result.identifier
	}
}

private struct EndpointIdentity: Decodable {
	let identifier: String

	private enum Keys: String, CodingKey {
		case machineIdentifier
		case snake = "machine_identifier"
	}

	init(from decoder: Decoder) throws {
		let values = try decoder.container(keyedBy: Keys.self)
		let camel = try values.decodeIfPresent(String.self, forKey: .machineIdentifier)
		let snake = try values.decodeIfPresent(String.self, forKey: .snake)
		guard let value = camel ?? snake, !value.isEmpty, value.utf8.count <= 256,
			value.utf8.allSatisfy({ (33...126).contains($0) }), camel == nil || snake == nil || camel == snake
		else { throw TautulliError.malformed }
		identifier = value
	}
}
