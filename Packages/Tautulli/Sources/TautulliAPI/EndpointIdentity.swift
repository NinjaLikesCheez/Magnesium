import Foundation

extension TautulliClient {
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
