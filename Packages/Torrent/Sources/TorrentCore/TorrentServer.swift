import Foundation

public struct TorrentServer: Sendable, Equatable, Hashable, Identifiable {
	public let id: String

	public var name: String
	public var type: TorrentServerType
	public var data: Data
	public var keychainData: Data?

	public init(id: String = UUID().uuidString, name: String, type: TorrentServerType, data: Data, keychainData: Data?) {
		self.id = id
		self.name = name
		self.type = type
		self.data = data
		self.keychainData = keychainData
	}
}

extension TorrentServer: Codable {
	public init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		name = try container.decode(String.self, forKey: .name)
		// Freeze legacy account names in place. The next encode persists the ID even after rename.
		id = try container.decodeIfPresent(String.self, forKey: .id) ?? name
		type = try container.decode(TorrentServerType.self, forKey: .type)
		data = try container.decode(Data.self, forKey: .data)
	}

	public enum CodingKeys: CodingKey {
		case id
		case name
		case type
		case data
	}
}
