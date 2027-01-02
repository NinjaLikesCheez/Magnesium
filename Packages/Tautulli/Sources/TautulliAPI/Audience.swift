import Foundation
import Network

public struct AudienceViewer: Decodable, Identifiable, Sendable {
	public let id: Int
	public let name: String
	public let username: String?
	public let archived: Bool
	public let hidden: Bool
	public let lastPlay: String?
	public let lastSeen: Date?
	public let seconds: Int?
	public let plays: Int?

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let user = fields.integer("user_id") else { throw TautulliError.malformed }
		id = user
		username = fields["username"]
		name = fields["friendly_name"] ?? username ?? "Unknown viewer"
		archived = fields.flag("is_archived") == true
		hidden = fields.flag("keep_history") == false || fields.flag("deleted_user") == true
		lastPlay = fields["last_played"]
		lastSeen = fields.integer("last_seen").flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
		seconds = fields.integer("duration")
		plays = fields.integer("plays")
	}

	public func matches(_ text: String) -> Bool {
		text.isEmpty || name.localizedCaseInsensitiveContains(text)
			|| username?.localizedCaseInsensitiveContains(text) == true || String(id) == text
	}
}

public struct AudienceStat: Decodable, Sendable {
	public let days: Int?
	public let player: String?
	public let plays: Int?
	public let seconds: Int?

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		days = fields.integer("query_days")
		player = fields["player_name"] ?? fields["platform"]
		plays = fields.integer("total_plays")
		seconds = fields.integer("total_time")
	}
}

public struct AudienceEvent: Decodable, Sendable, Identifiable {
	public let id: Int
	public let address: String?
	public let device: String?
	public let date: Date?
	public let plays: Int?

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let row = fields.integer("row_id") ?? fields.integer("id") else { throw TautulliError.malformed }
		id = row
		address = fields["ip_address"]
		device = fields["browser"] ?? fields["player"] ?? fields["platform"]
		date = (fields.integer("timestamp") ?? fields.integer("last_seen")).map { Date(timeIntervalSince1970: Double($0)) }
		plays = fields.integer("play_count")
	}
}

public struct AudiencePage<Row: Decodable & Sendable>: Decodable, Sendable {
	public let rows: [Row]
	private let count: Int?
	fileprivate let users: [Int?]

	public init(from decoder: Decoder) throws {
		count = try StreamFields(decoder).integer("recordsFiltered")
		var data = try decoder.container(keyedBy: StreamKey.self).nestedUnkeyedContainer(forKey: StreamKey("data"))
		var values: [Row] = []
		var ids: [Int?] = []
		while !data.isAtEnd {
			let record = try data.superDecoder()
			ids.append(try StreamFields(record).integer("user_id"))
			values.append(try Row(from: record))
		}
		rows = values
		users = ids
	}

	public func hasMore(after offset: Int) -> Bool {
		count.map { $0 > offset } ?? (rows.count == 25)
	}
}

private struct AudienceResult: Decodable, Sendable {
	struct Net: Decodable, Sendable { let description: String? }
	let city: String?
	let region: String?
	let country: String?
	let nets: [Net]?
}

extension TautulliClient {
	public func audience() async throws -> [AudienceViewer] {
		var rows: [AudienceViewer] = []
		var seen = Set<Int>()
		while true {
			let page: AudiencePage<AudienceViewer> = try await request(
				"get_users_table", parameters: ["include_archived": "1", "start": String(rows.count), "length": "25"])
			guard page.rows.allSatisfy({ seen.insert($0.id).inserted }) else { throw TautulliError.malformed }
			rows += page.rows
			guard page.hasMore(after: rows.count) else { return rows }
			guard !page.rows.isEmpty else { throw TautulliError.malformed }
		}
	}

	public func audiencePeriods(_ user: Int) async throws -> [AudienceStat] {
		try await request(
			"get_user_watch_time_stats",
			parameters: ["user_id": String(user), "include_archived": "1", "query_days": "1,7,30,0"])
	}

	public func audiencePlayers(_ user: Int) async throws -> [AudienceStat] {
		try await request("get_user_player_stats", parameters: ["user_id": String(user), "include_archived": "1"])
	}

	public func audienceHistory(_ user: Int, start: Int) async throws -> AudiencePage<Play> {
		var query = HistoryQuery()
		query.user = String(user)
		let page: AudiencePage<Play> = try await request("get_history", parameters: query.parameters(start: start))
		guard page.users.allSatisfy({ $0 == user }) else { throw TautulliError.malformed }
		return page
	}

	public func audienceAccess(_ user: Int, logins: Bool, start: Int) async throws -> AudiencePage<AudienceEvent> {
		var parameters = ["user_id": String(user), "start": String(start), "length": "25", "order_dir": "desc"]
		parameters["order_column"] = logins ? "timestamp" : "last_seen"
		if !logins { parameters["include_archived"] = "1" }
		let page: AudiencePage<AudienceEvent> = try await request(
			logins ? "get_user_logins" : "get_user_ips", parameters: parameters)
		guard page.users.allSatisfy({ $0 == user }) else { throw TautulliError.malformed }
		return page
	}

	public func audienceLookup(_ address: String, ownership: Bool) async throws -> String? {
		guard Self.audiencePublicAddress(address) else { throw TautulliError.malformed }
		let result: AudienceResult = try await request(
			ownership ? "get_whois_lookup" : "get_geoip_lookup", parameters: ["ip_address": address])
		let values = ownership ? result.nets?.map(\.description) ?? [] : [result.city, result.region, result.country]
		let text = values.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
			.filter { !$0.isEmpty }.joined(separator: ", ")
		return text.isEmpty ? nil : text
	}

	public static func audiencePublicAddress(_ address: String) -> Bool {
		guard !address.isEmpty, address.utf8.count <= 45,
			address.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == ":") })
		else { return false }
		if let ip = IPv4Address(address) {
			let bytes = Array(ip.rawValue)
			guard bytes.map(String.init).joined(separator: ".") == address else { return false }
			switch (bytes[0], bytes[1], bytes[2]) {
			case (0, _, _), (10, _, _), (100, 64...127, _), (127, _, _), (169, 254, _), (172, 16...31, _),
				(192, 0, _), (192, 88, 99), (192, 168, _), (198, 18...19, _), (198, 51, 100), (203, 0, 113),
				(224..., _, _):
				return false
			default: return true
			}
		}
		guard let ip = IPv6Address(address) else { return false }
		// Global unicast only; exclude protocol assignments, documentation and 6to4 tunnels.
		let bytes = Array(ip.rawValue)
		switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
		case (0x20, 1, 0...1, _), (0x20, 1, 0x0d, 0xb8), (0x20, 2, _, _), (0x3f, 0xff, 0...15, _): return false
		case (0x20...0x3f, _, _, _): return true
		default: return false
		}
	}
}
