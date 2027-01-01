import Foundation

package struct MediaMatch: Decodable, Sendable {
	let key: Int
	package let movie: Int?
	package let series: Int?
	package let season: Int?
	package let episode: Int?

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let key = fields.integer("rating_key"), key > 0 else { throw TautulliError.malformed }
		self.key = key
		let values = try decoder.container(keyedBy: StreamKey.self)
		func identifiers(_ key: String) -> [String] {
			(try? values.decode([String].self, forKey: StreamKey(key))) ?? []
		}
		movie = fields["media_type"] == "movie" ? Self.provider(identifiers("guids"), scheme: "tmdb") : nil
		series = fields["media_type"] == "episode" ? Self.provider(identifiers("grandparent_guids"), scheme: "tvdb") : nil
		season = fields.integer("parent_media_index")
		episode = fields.integer("media_index")
	}

	static func provider(_ entries: [String], scheme: String) -> Int? {
		let prefix = scheme + "://"
		let candidates = Set(entries.filter { $0.hasPrefix(prefix) })
		guard candidates.count == 1, let value = candidates.first,
			let id = Int(value.dropFirst(prefix.count)), id > 0, prefix + String(id) == value
		else { return nil }
		return id
	}

	func plexURL(machine: String) -> URL? {
		guard (1...128).contains(machine.count),
			machine.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
		else { return nil }
		return URL(string: "https://app.plex.tv/desktop/#!/server/\(machine)/details?key=%2Flibrary%2Fmetadata%2F\(key)")
	}
}

extension TautulliClient {
	package func mediaMatch(_ key: String) async throws -> MediaMatch {
		guard let number = Int(key), number > 0, String(number) == key else { throw TautulliError.malformed }
		let result: MediaMatch = try await request("get_metadata", parameters: ["rating_key": key])
		guard result.key == number else { throw TautulliError.malformed }
		return result
	}

	package func plexDestination(_ match: MediaMatch) async throws -> URL? {
		struct Identity: Decodable, Sendable {
			let machine: String
			enum CodingKeys: String, CodingKey { case machine = "machine_identifier" }
		}
		let identity: Identity = try await request("get_server_identity")
		return match.plexURL(machine: identity.machine)
	}
}
