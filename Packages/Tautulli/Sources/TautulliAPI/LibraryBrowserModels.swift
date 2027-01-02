import Foundation

package struct BrowserPage<Row: Decodable & Sendable & Identifiable>: Decodable, Sendable where Row.ID == String {
	package let rows: [Row]
	package let total: Int?
	package let bytes: Int?
	package let scanned: Date?
	package let unavailable: Int
	package let paged: Bool

	init(_ rows: [Row], paged: Bool = false, total: Int? = nil, bytes: Int? = nil, scanned: Date? = nil) {
		self.rows = rows.filter { !$0.id.isEmpty }
		unavailable = rows.count - self.rows.count
		self.total = total
		self.bytes = bytes
		self.scanned = scanned
		self.paged = paged
	}

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		let container = try decoder.container(keyedBy: StreamKey.self)
		let rows = try container.decode([Row].self, forKey: StreamKey("data"))
		self.init(
			rows, paged: true, total: fields.integer("recordsFiltered") ?? fields.integer("recordsTotal"),
			bytes: fields.integer("total_file_size"), scanned: fields.timestamp("last_refreshed"))
	}
}

private extension StreamFields {
	func timestamp(_ field: String) -> Date? {
		guard let seconds = integer(field), seconds > 0 else { return nil }
		return Date(timeIntervalSince1970: Double(seconds))
	}
}

package struct BrowserLibrary: Decodable, Identifiable, Sendable {
	package let id: String
	package let title: String
	package let kind: String
	package let count: Int?
	package let parents: Int?
	package let children: Int?
	package let archived: Bool
	package let historyEnabled: Bool?
	package let seconds: Int?

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let section = fields["section_id"] else { throw TautulliError.malformed }
		id = section
		title = fields["section_name"] ?? "Library #\(section)"
		kind = fields["section_type"]?.lowercased() ?? "media"
		count = fields.integer("count")
		parents = fields.integer("parent_count")
		children = fields.integer("child_count")
		archived = fields.flag("is_archived") == true
		historyEnabled = fields.flag("keep_history")
		seconds = fields.integer("duration")
	}
}

package struct LibraryMedia: Decodable, Identifiable, Sendable {
	package let id: String
	package let title: String
	package let year: String?
	package let edition: String?
	package let kind: String
	package let groupID: String
	package let groupTitle: String?
	package let bytes: Int?
	package let format: String?
	package let lastPlay: Date?
	package let plays: Int?
	package let versions: [String]
	package let added: Date?
	package let section: String?
	package let guid: String?

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		id = fields["rating_key"] ?? ""
		title = fields["title"] ?? fields["full_title"] ?? fields["sort_title"] ?? "Unavailable item"
		year = fields["year"]
		edition = fields["edition_title"]
		kind = fields["media_type"]?.lowercased() ?? "media"
		section = fields["section_id"]
		guid = fields["guid"]
		let prefix: String? =
			switch kind {
			case "episode": fields["grandparent_rating_key"] == nil ? "parent" : "grandparent"
			case "track", "album": "parent"
			default: nil
			}
		if let prefix, let parent = fields["\(prefix)_rating_key"] {
			groupID = "\(kind):\(parent)"
			groupTitle = fields["\(prefix)_title"] ?? "Group #\(parent)"
		} else {
			groupID = "item:\(id)"
			groupTitle = nil
		}
		bytes = fields.integer("file_size")
		format = fields["container"]
		lastPlay = fields.timestamp("last_played")
		plays = fields.integer("play_count")
		added = fields.timestamp("added_at")
		let values = try decoder.container(keyedBy: StreamKey.self)
		let media = try values.decodeIfPresent([Version].self, forKey: StreamKey("media_info"))
		versions = media?.map(\.label) ?? []
	}

	private struct Version: Decodable {
		let label: String
		init(from decoder: Decoder) throws {
			let fields = try StreamFields(decoder)
			let parts = [fields["container"], fields["video_resolution"], fields["video_codec"], fields["audio_codec"]]
			let text = parts.compactMap { $0 }.joined(separator: " · ")
			label = text.isEmpty ? "Format unavailable" : text
		}
	}
}

package struct BrowserStat: Decodable, Sendable {
	package let viewer: String?
	package let plays: Int?
	package let seconds: Int?
	package let days: Int?

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		viewer = fields["friendly_name"]
		plays = fields.integer("total_plays")
		seconds = fields.integer("total_time")
		days = fields.integer("query_days")
	}
}
