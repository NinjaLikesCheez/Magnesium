import Foundation

public struct HistoryQuery: Hashable, Sendable {
	public var search = ""
	public var user = ""
	public var library = ""
	public var media = ""
	public var decision = ""
	public var day = ""
	public var grouped = false
	public var archived = true
	public var ascending = false
	public var sort = "date"
	public let ratingKey: String?

	fileprivate let keyField: String

	public init(ratingKey: String? = nil, kind: String? = nil) {
		self.ratingKey = ratingKey
		switch kind {
		case "show", "artist": keyField = "grandparent_rating_key"
		case "season", "album": keyField = "parent_rating_key"
		default: keyField = "rating_key"
		}
	}

	func parameters(start: Int) -> [String: String] {
		var values = [
			"start": String(start), "length": "25", "include_activity": "0", "grouping": grouped ? "1" : "0",
			"include_archived": archived ? "1" : "0", "order_column": sort, "order_dir": ascending ? "asc" : "desc",
			"search": search, "user_id": user, "section_id": library, "start_date": day,
			"media_type": media, "transcode_decision": decision,
		]
		// Tautulli 2.19.2 applies start_date to the exact server-local day, not a lower bound.
		values[keyField] = ratingKey
		return values.filter { !$0.value.isEmpty }
	}
}

public struct HistoryOption: Identifiable, Decodable, Sendable {
	public let id: String
	public let name: String
	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let key = fields["section_id"] ?? fields["user_id"] else { throw TautulliError.malformed }
		id = key
		let label = fields["section_name"] ?? fields["friendly_name"] ?? "Unknown"
		name = label + " (#\(key))" + (fields.flag("is_archived") == true ? " · Archived" : "")
	}
}

public struct HistoryPage: Decodable, Sendable {
	public let rows: [Play]
	public let count: Int?

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		count = fields.integer("recordsFiltered")
		rows = try decoder.container(keyedBy: StreamKey.self).decode([Play].self, forKey: StreamKey("data"))
	}
}

public struct Play: Decodable, Identifiable, Sendable {
	public let id: Int
	fileprivate let parent: String?
	fileprivate let grandparent: String?
	public let ratingKey: String?
	public let date: Date?
	public let title: String
	public let viewer: String
	public let player: String
	public let location: String
	public let archived: Bool
	public let percent: Int?
	public let groupCount: Int
	public let details: StreamData

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let row = fields.integer("row_id"), row > 0 else { throw TautulliError.malformed }
		id = row
		parent = fields["parent_rating_key"]
		grandparent = fields["grandparent_rating_key"]
		ratingKey = fields["rating_key"]
		date = (fields.integer("date") ?? fields.integer("started")).map { Date(timeIntervalSince1970: Double($0)) }
		title = fields["full_title"] ?? fields["title"] ?? "Unavailable item"
		viewer = fields["friendly_name"] ?? fields["user"] ?? "Unknown viewer"
		player = fields["player"] ?? "Unknown player"
		location = fields["location"]?.uppercased() ?? "Unknown"
		archived = fields.flag("library_is_archived") == true || fields.flag("user_is_archived") == true
		percent = fields.integer("percent_complete").map { min($0, 100) }
		groupCount = fields.integer("group_count") ?? 1
		details = StreamData(fields)
	}
}

extension TautulliClient {
	public func history(_ query: HistoryQuery, start: Int) async throws -> HistoryPage {
		let page: HistoryPage = try await request("get_history", parameters: query.parameters(start: start))
		let path: KeyPath<Play, String?> =
			switch query.keyField {
			case "parent_rating_key": \.parent
			case "grandparent_rating_key": \.grandparent
			default: \.ratingKey
			}
		if let key = query.ratingKey, page.rows.contains(where: { $0[keyPath: path] != key }) {
			// An ignored rating-key filter must not silently compare unrelated plays.
			throw TautulliError.malformed
		}
		return page
	}

	public func historicalDetails(_ play: Play) async throws -> StreamData {
		let details: StreamData = try await request("get_stream_data", parameters: ["row_id": String(play.id)])
		if let key = details.ratingKey, let expected = play.ratingKey, key != expected { throw TautulliError.malformed }
		return details
	}

	public func historyOptions(libraries: Bool) async throws -> [HistoryOption] {
		try await request(libraries ? "get_library_names" : "get_user_names", parameters: ["include_archived": "1"])
	}
}
