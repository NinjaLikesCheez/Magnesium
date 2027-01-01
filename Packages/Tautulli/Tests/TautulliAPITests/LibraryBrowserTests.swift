import Foundation
import Testing

@testable import TautulliAPI

@Suite struct LibraryBrowserTests {
	private func client(_ inspect: @escaping @Sendable (String) -> String) throws -> TautulliClient {
		let server = try Connection(address: "https://example.invalid/proxy", apiKey: "synthetic")
		return TautulliClient(connection: server) { request in
			let url = try #require(request.url)
			let payload = inspect(url.query ?? "")
			let body = #"{"response":{"result":"success","data":\#(payload)}}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
	}

	@Test func mixedLibraries() async throws {
		let service = try client { query in
			#expect(query.contains("cmd=get_libraries_table"))
			#expect(query.contains("include_archived=1"))
			return #"""
				{"recordsFiltered":"2","data":[{"section_id":2,"section_type":"Show","child_count":"120"},
				{"section_id":"5","section_type":"movie","is_archived":1,"count":0}]}
				"""#
		}
		let page = try await service.browserLibraries(start: 0)
		#expect(page.rows.map(\.id) == ["2", "5"])
		#expect(page.rows.first?.children == 120)
		#expect(page.rows.last?.archived == true)
		#expect(page.rows.last?.count == 0)
		#expect(page.bytes == nil)
	}

	@Test func pagedRecent() async throws {
		let page = try await client { query in
			#expect(query.contains("section_id=2") && query.contains("count=25") && query.contains("start=250"))
			#expect(!query.contains("media_type"))
			let items = (251...275).map { #"{"rating_key":\#($0),"media_type":"episode","grandparent_rating_key":1}"# }
			return #"{"recently_added":[\#(items.joined(separator: ","))]}"#
		}.browserRecent(section: "2", start: 250)
		#expect(page.rows.count == 25)
		#expect(Set(page.rows.map(\.groupID)).count == 1)
		#expect(page.rows.last?.id == "275")
	}

	@Test func searchAndVersions() async throws {
		let results = try await client { query in
			#expect(query.contains("query=A%2BB%20%26%20C"))
			return #"""
				{"results_list":{"movie":[{"title":"A","rating_key":1,"year":1980},
				{"title":"A","rating_key":2,"year":2010}]}}
				"""#
		}.browserSearch("A+B & C")
		#expect(results.rows.map(\.id) == ["1", "2"])
		let movie = try await client { query in
			#expect(query.contains("cmd=get_metadata"))
			return #"{"rating_key":1,"edition_title":"Extended","media_info":[{"container":"mp4"},{"container":"mkv"}]}"#
		}.browserMetadata("1")
		#expect(movie.versions == ["mp4", "mkv"])
		#expect(movie.edition == "Extended")
	}

	@Test(arguments: ["artist", "album", "show", "season", "collection", "playlist"])
	func children(kind: String) async throws {
		let page = try await client { query in
			#expect(query.contains("rating_key=7"))
			#expect(query.contains("media_type=\(kind)"))
			return #"{"children_list":[{"rating_key":8},{"rating_key":null}]}"#
		}.browserChildren("7", kind: kind)
		#expect(page.rows.first?.id == "8")
		#expect(page.unavailable == 1)
	}

	@Test func partialInventory() async throws {
		let page = try await client { query in
			#expect(query.contains("start=25") && query.contains("length=25"))
			#expect(query.contains("order_column=last_played") && query.contains("order_dir=asc"))
			#expect(!query.contains("refresh"))
			return #"""
				{"recordsFiltered":100,"total_file_size":"9000000000","data":[
				{"rating_key":7,"title":"A","edition_title":"Short","last_played":0},
				{"rating_key":8,"title":"A","edition_title":"Long","play_count":0}]}
				"""#
		}.browserInventory(section: "3", sort: .oldest, start: 25)
		#expect(page.total == 100)
		#expect(page.bytes == 9_000_000_000)
		#expect(page.rows.map(\.edition) == ["Short", "Long"])
		#expect(page.rows.first?.lastPlay == nil)
		#expect(page.rows.first?.plays == nil)
		#expect(page.rows.last?.plays == 0)
	}

	@Test func activeViewersAreDistinctAndScoped() async throws {
		let count = try await client { query in
			#expect(query.contains("cmd=get_activity"))
			return #"""
				{"sessions":[{"section_id":2,"user_id":3},{"section_id":"2","user_id":"3"},{"section_id":5,"user_id":4}]}
				"""#
		}.browserViewers(section: "2")
		#expect(count == 1)
	}

	@Test func itemWatchTime() async throws {
		let stats = try await client { query in
			#expect(query.contains("cmd=get_item_watch_time_stats") && query.contains("rating_key=72"))
			return #"[{"query_days":30,"total_time":"600","total_plays":2}]"#
		}.browserStats(key: "72", kind: "show", viewers: false)
		#expect(stats.first?.seconds == 600)
	}

	@Test(arguments: [true, false]) func collectionAndPlaylistTables(playlists: Bool) async throws {
		let result = try await client { query in
			#expect(query.contains(playlists ? "get_playlists_table" : "get_collections_table"))
			#expect(query.contains("section_id=4"))
			#expect(query.contains("start=25") && query.contains("length=25"))
			return #"{"recordsTotal":51,"data":[{"rating_key":"17","title":"Saturday"}]}"#
		}.browserLists(section: "4", playlists: playlists, start: 25)
		#expect(result.rows.first?.id == "17")
		#expect(result.paged && result.total == 51)
	}

	@Test func boundedArtwork() throws {
		let server = try Connection(address: "https://example.invalid/proxy", apiKey: "synthetic")
		let art = LibraryArtwork(connection: server)
		let request = try art.request("42")
		#expect(request.url?.path == "/proxy/api/v2")
		#expect(request.url?.query?.contains("width=120") == true)
		#expect(request.url?.query?.contains("synthetic") == false)
		#expect(throws: TautulliError.invalidConnection) { _ = try art.request("https://example.invalid") }
	}
}
