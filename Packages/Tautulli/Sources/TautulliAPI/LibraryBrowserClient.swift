import Foundation

package enum BrowserSort: String, CaseIterable, Sendable {
	case largest = "file_size"
	case format = "container"
	case oldest = "last_played"
}

extension TautulliClient {
	package func browserLibraries(start: Int) async throws -> BrowserPage<BrowserLibrary> {
		try await request(
			"get_libraries_table",
			parameters: [
				"include_archived": "1", "start": String(start), "length": "25", "order_column": "section_name",
				"order_dir": "asc",
			])
	}

	package func browserInventory(
		section: String, sort: BrowserSort, start: Int
	) async throws -> BrowserPage<LibraryMedia> {
		let page: BrowserPage<LibraryMedia> = try await request(
			"get_library_media_info",
			parameters: [
				"section_id": section, "start": String(start), "length": "25", "include_archived": "1",
				"order_column": sort.rawValue, "order_dir": sort == .largest ? "desc" : "asc",
			])
		guard page.rows.allSatisfy({ $0.section == nil || $0.section == section }) else { throw TautulliError.malformed }
		return page
	}

	package func browserRecent(section: String, start: Int) async throws -> BrowserPage<LibraryMedia> {
		let result: [String: [LibraryMedia]] = try await request(
			"get_recently_added",
			parameters: [
				"section_id": section, "start": String(start), "count": "25",
			])
		guard let rows = result["recently_added"], rows.allSatisfy({ $0.section == nil || $0.section == section })
		else { throw TautulliError.malformed }
		return BrowserPage(rows, paged: true)
	}

	package func browserSearch(_ query: String) async throws -> BrowserPage<LibraryMedia> {
		struct Results: Decodable {
			let groups: [String: [LibraryMedia]]
			enum CodingKeys: String, CodingKey { case groups = "results_list" }
		}
		let result: Results = try await request("search", parameters: ["query": query, "limit": "25"])
		return BrowserPage(result.groups.keys.sorted().flatMap { result.groups[$0] ?? [] })
	}

	package func browserMetadata(_ key: String) async throws -> LibraryMedia {
		let item: LibraryMedia = try await request("get_metadata", parameters: ["rating_key": key])
		guard item.id == key else { throw TautulliError.malformed }
		return item
	}

	package func browserChildren(_ key: String, kind: String) async throws -> BrowserPage<LibraryMedia> {
		struct Children: Decodable {
			let rows: [LibraryMedia]
			enum CodingKeys: String, CodingKey { case rows = "children_list" }
		}
		let children: Children = try await request(
			"get_children_metadata",
			parameters: [
				"rating_key": key, "media_type": kind,
			])
		return BrowserPage(children.rows)
	}

	package func browserLists(section: String, playlists: Bool) async throws -> BrowserPage<LibraryMedia> {
		let command = playlists ? "get_playlists_table" : "get_collections_table"
		struct Lists: Decodable { let data: [LibraryMedia] }
		let result: Lists = try await request(command, parameters: ["section_id": section])
		return BrowserPage(result.data)
	}

	package func browserStats(key: String, kind: String?, viewers: Bool) async throws -> [BrowserStat] {
		let scope = kind == nil ? "library" : "item"
		let metric = viewers ? "user" : "watch_time"
		var parameters = [kind == nil ? "section_id" : "rating_key": key, "include_archived": "1"]
		parameters["media_type"] = kind
		if !viewers { parameters["query_days"] = "7,30,0" }
		return try await request("get_\(scope)_\(metric)_stats", parameters: parameters)
	}

	package func browserViewers(section: String) async throws -> Int {
		struct Session: Decodable {
			let section: String?
			let user: String?
			init(from decoder: Decoder) throws {
				let fields = try StreamFields(decoder)
				section = fields["section_id"]
				user = fields["user_id"] ?? fields["user"]
			}
		}
		struct Snapshot: Decodable { let sessions: [Session] }
		let result: Snapshot = try await request("get_activity")
		let matches = result.sessions.filter { $0.section == section }
		return Set(matches.compactMap(\.user)).count
	}
}
