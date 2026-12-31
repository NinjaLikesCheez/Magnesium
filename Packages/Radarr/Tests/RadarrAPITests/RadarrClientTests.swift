import Foundation
import Testing

@testable import RadarrAPI

actor Spy: RadarrTransport {
	private(set) var requests: [URLRequest] = []
	let respond: @Sendable (URLRequest) async throws -> (Data, URLResponse)

	init(_ respond: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
		self.respond = respond
	}

	init(_ body: Data, status: Int = 200, type: String = "application/json", finalURL: URL? = nil) {
		respond = { request in
			let url = try #require(finalURL ?? request.url)
			let response = try #require(
				HTTPURLResponse(
					url: url, statusCode: status, httpVersion: nil,
					headerFields: ["Content-Type": type, "Location": "https://other.invalid"]))
			return (body, response)
		}
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		requests.append(request)
		return try await respond(request)
	}
}

func client(_ spy: Spy) throws -> RadarrClient {
	try RadarrClient(
		baseURL: #require(URL(string: "https://local.invalid:8443/media%20box/radarr/")),
		apiKey: { "synthetic" }, transport: spy)
}

@Suite struct RootClientTests {
	@Test(arguments: [#"\\archive\A + B\"#, #"X:\Media\"#, "/media/A + B/#?&%/"])
	func preservesOpaquePaths(_ path: String) async throws {
		let body = #"{"parent":"","directories":[{"type":"drive","path":"X:\\"},{"type":"file","path":"x"}]}"#
		let spy = Spy(Data(body.utf8))
		let listing = try await client(spy).folders(at: path)
		#expect(listing.parent == "")
		#expect(listing.directories.map(\.path) == [#"X:\"#])
		let url = try #require(await spy.requests.first?.url)
		#expect(url.path.hasSuffix("/radarr/api/v3/filesystem"))
		let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
		#expect(items.contains(URLQueryItem(name: "path", value: path)))
		#expect(items.contains(URLQueryItem(name: "allowFoldersWithoutTrailingSlashes", value: "true")))
		#expect(url.query?.contains("+") == false)
	}

	@Test func onlySendsPathAndDeletesConfigurationByID() async throws {
		let body = #"{"id":9,"path":"/Movies","accessible":true,"unmappedFolders":[{"name":"Example"}]}"#
		let spy = Spy(Data(body.utf8), status: 201)
		let api = try client(spy)
		let root = try await api.addRootFolder(path: "/Movies/")
		#expect(root.freeSpace == nil)
		#expect(root.unmappedFolders?.first?.name == "Example")
		try await api.removeRootFolder(id: root.id)
		await #expect(throws: RadarrError.validation) { try await api.removeRootFolder(id: -1) }
		await #expect(throws: RadarrError.validation) { try await api.addRootFolder(path: "  ") }
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["POST", "DELETE"])
		let payload = try JSONDecoder().decode([String: String].self, from: #require(requests.first?.httpBody))
		#expect(payload == ["path": "/Movies/"])
		#expect(requests.last?.url?.path.hasSuffix("/rootfolder/9") == true)
		#expect(requests.last?.url?.query == nil)
		#expect(requests.last?.httpBody == nil)
	}
}

@Suite struct MovieMonitoringClientTests {
	@Test func unmonitorOnlyTouchesTheMovieAndKeepsTheFile() async throws {
		let fresh = #"{"id":9,"monitored":true,"minimumAvailability":"inCinemas","movieFileId":31,"tags":[7]}"#
		let spy = Spy { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let edited = fresh.replacingOccurrences(of: "true", with: "false")
			return (Data((request.httpMethod == "GET" ? fresh : "[\(edited)]").utf8), response)
		}
		let result = try await client(spy).updateMovie(9, change: .monitored(false))
		#expect(result.summary.monitored == false)
		#expect(result.summary.movieFileId == 31)
		#expect(result.summary.minimumAvailability == "inCinemas")
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["GET", "PUT"])
		#expect(requests.first?.url?.path.hasSuffix("/api/v3/movie/9") == true)
		let put = try #require(requests.last)
		#expect(put.url?.path.hasSuffix("/api/v3/movie/editor") == true)
		#expect(put.url?.query == nil)
		let payload = try JSONSerialization.jsonObject(with: #require(put.httpBody)) as? NSDictionary
		#expect(payload == ["movieIds": [9], "monitored": false] as NSDictionary)
	}

	@Test func sameFileKeepsConcurrentQualityAndMetadataCorrections() async throws {
		let spy = Spy { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let fresh = #"""
				{"id":9,"monitored":true,"movieFileId":31,"movieFile":{
				"quality":{"quality":{"name":"HDTV"}},"edition":"Extended","mediaInfo":{"videoCodec":"AVC"},
				"customFormats":[{"name":"HDR"}],"customFormatScore":75}}
				"""#
			let edited = #"""
				[{"id":9,"monitored":false,"movieFileId":31,"movieFile":{
				"quality":{"quality":{"name":"Bluray"}},"edition":null,"mediaInfo":{"videoCodec":"HEVC"},
				"customFormats":[],"customFormatScore":0}}]
				"""#
			return (Data((request.httpMethod == "GET" ? fresh : edited).utf8), response)
		}
		let result = try await client(spy).updateMovie(9, change: .monitored(false))
		let file = try #require(result.metadata.movieFile)
		#expect(file.quality?.quality?.name == "Bluray")
		#expect(file.edition == nil)
		#expect(file.mediaInfo?.videoCodec == "HEVC")
		#expect(file.customFormats?.first?.name == "HDR")
		#expect(file.customFormatScore == 75)
	}

	@Test func replacementFileDoesNotInheritPreviousFormats() async throws {
		let spy = Spy { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			let fresh = #"{"id":9,"monitored":true,"movieFileId":31,"movieFile":{"customFormatScore":75}}"#
			let edited = #"[{"id":9,"monitored":false,"movieFileId":32,"movieFile":{"size":1024}}]"#
			return (Data((request.httpMethod == "GET" ? fresh : edited).utf8), response)
		}
		let result = try await client(spy).updateMovie(9, change: .monitored(false))
		#expect(result.summary.movieFileId == 32)
		#expect(result.metadata.movieFile?.size == 1024)
		#expect(result.metadata.movieFile?.customFormatScore == nil)
	}

	@Test func alreadyAppliedChangeSkipsWrite() async throws {
		let spy = Spy(Data(#"{"id":9,"monitored":false}"#.utf8))
		_ = try await client(spy).updateMovie(9, change: .monitored(false))
		#expect(await spy.requests.map(\.httpMethod) == ["GET"])
	}
}

@Suite struct MovieFilterClientTests {
	private let rules = #"[{"key":"monitored","type":"equal","value":[false]},"#
		+ #"{"key":"year","type":"greaterThan","value":[2000]}]"#

	@Test func movieScopeAndTypedWrites() async throws {
		let resource = #"{"id":8,"type":"movieIndex","label":"Later","filters":\#(rules)}"#
		let list = #"[{"id":9,"type":"discoverMovie","filters":null},\#(resource)]"#
		let items = try await client(Spy(Data(list.utf8))).movieFilters()
		#expect(items.map(\.id) == [8])
		let filter = try #require(items.first)
		let create = Spy(Data(resource.utf8), status: 201)
		let saved = try await client(create).saveMovieFilter(label: "Later", rules: filter.filters, replacing: nil)
		#expect(saved == filter)
		let update = Spy(Data(resource.utf8), status: 202)
		_ = try await client(update).saveMovieFilter(label: "Later", rules: filter.filters, replacing: filter)
		let remove = Spy(Data())
		try await client(remove).deleteMovieFilter(filter)
		let created = await create.requests
		let updated = await update.requests
		let requests = await created + updated + remove.requests
		#expect(requests.map(\.httpMethod) == ["POST", "PUT", "DELETE"])
		for (index, request) in requests.enumerated() {
			let path = "/radarr/api/v3/customfilter" + (index == 0 ? "" : "/8")
			#expect(request.url?.path.hasSuffix(path) == true)
			#expect(request.url?.query == nil)
			if index == 2 { #expect(request.httpBody == nil); continue }
			let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
			let expected = try JSONSerialization.jsonObject(with: Data(resource.utf8)) as? NSDictionary
			let payload = try #require(expected?.mutableCopy() as? NSMutableDictionary)
			if index == 0 { payload.removeObject(forKey: "id") }
			#expect(body == payload)
		}
	}

	@Test func unknownRootPropertiesAndMultipleValuesPreventLossyUpdates() async throws {
		let list = """
			[{"id":2,"type":"movieIndex","label":"Later","filters":\(rules),"future":true},
			{"id":3,"type":"movieIndex","label":"Either","filters":[{"key":"year","type":"equal","value":[1999,2000]}]}]
			"""
		let items = try await client(Spy(Data(list.utf8))).movieFilters()
		#expect(items.map(\.supported) == [false, false])
	}

	@Test func mismatchedIdentityIsUncertain() async throws {
		let resource = #"{"id":8,"type":"movieIndex","label":"Later","filters":\#(rules)}"#
		let items = try await client(Spy(Data("[\(resource)]".utf8))).movieFilters()
		let original = try #require(items.first)
		let spy = Spy(Data(resource.replacingOccurrences(of: "8", with: "9").utf8), status: 202)
		let api = try client(spy)
		await #expect(throws: RadarrWriteError.uncertain) {
			try await api.saveMovieFilter(label: "Later", rules: original.filters, replacing: original)
		}
		#expect(await spy.requests.count == 1)
	}

	@Test(arguments: [#""future""#, #""equal""#])
	func opaqueClausesCannotBeOverwritten(_ operation: String) async throws {
		let body = """
		[{"id":1,"type":"movieIndex","label":"Later","filters":[
		{"key":"monitored","type":\(operation),"value":[true],"future":{"list":[null,1.25]}}]}]
		"""
		let spy = Spy(Data(body.utf8))
		let api = try client(spy)
		let items = try await api.movieFilters()
		let original = try #require(items.first)
		#expect(!original.supported)
		let data = try JSONEncoder().encode(original.filters)
		let roundTrip = try JSONSerialization.jsonObject(with: data) as? NSArray
		let objects = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [[String: Any]]
		#expect(roundTrip == objects?.first?["filters"] as? NSArray)
		let valid = try JSONDecoder().decode([MovieRule].self, from: Data(rules.utf8))
		await #expect(throws: RadarrError.validation) {
			try await api.saveMovieFilter(label: "New", rules: valid, replacing: original)
		}
		#expect(await spy.requests.count == 1)
	}
}

@Suite struct ExternalReleaseClientTests {
	private let title = "Orbit+2026 & HD"
	private let link = "https://source.invalid/file?sample=1+2"

	@Test func previewOnlySendsTitleToRadarr() async throws {
		let spy = Spy(Data("""
			{"title":"Orbit+2026 & HD","movie":{"id":7,"title":"Orbit","year":2026},
			 "parsedMovieInfo":{"quality":{"quality":{"id":4,"name":"HD"}}}}
			""".utf8))
		let preview = try await client(spy).parseRelease(title)
		#expect(preview.movie?.id == 7)
		#expect(preview.quality == "HD")
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "GET")
		#expect(request.httpBody == nil)
		#expect(request.url?.host == "local.invalid")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/parse") == true)
		#expect(request.url?.query == "title=Orbit%2B2026%20%26%20HD")
	}

	@Test(arguments: ["", "file:///sample", "https://", "//host/path", "https://bad host/path",
		"https://name@source.invalid", "https://source.invalid:99999", "magnet:?xt=invalid", "ftp://source.invalid"])
	func invalidSourceCannotBecomeARequest(_ input: String) {
		#expect(ExternalRelease(title: title, link: input, kind: .torrent, published: .now) == nil)
	}

	@Test func pushUsesOnlySupportedFieldsAndChecksTheDecision() async throws {
		let release = try #require(ExternalRelease(title: title, link: link, kind: .usenet,
			published: .init(timeIntervalSince1970: 0)))
		#expect(!String(reflecting: release).contains("source.invalid"))
		let spy = Spy(Data("""
			[{"title":"Orbit+2026 & HD","downloadUrl":"\(link)","protocol":"usenet","mappedMovieId":7,
			  "approved":true,"rejected":false,"temporarilyRejected":false}]
			""".utf8))
		let result = try await client(spy).push(release, expectedMovieID: 7)
		#expect(result == .approved)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "POST")
		#expect(request.url?.host == "local.invalid")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/release/push") == true)
		#expect(request.url?.query == nil)
		let data = try #require(request.httpBody)
		let body = try JSONDecoder().decode([String: String].self, from: data)
		#expect(body == ["title": title, "downloadUrl": link, "protocol": "usenet", "publishDate": "1970-01-01T00:00:00Z"])
	}

	@Test func equivalentLinksShareClaimsWithoutRetainingTheLink() throws {
		let first = try #require(ExternalRelease(title: title, link: link, kind: .usenet, published: .now))
		let second = try #require(ExternalRelease(title: "Other", link: "https://SOURCE.invalid:443/file?sample=1+2",
			kind: .torrent, published: .now))
		#expect(first.identity == second.identity)
		let magnet = "magnet:?xt=urn:btih:" + String(repeating: "a", count: 40)
		let one = try #require(ExternalRelease(title: title, link: magnet, kind: .torrent, published: .now))
		let two = try #require(ExternalRelease(title: title, link: magnet + "&dn=Film", kind: .torrent, published: .now))
		#expect(one.identity == two.identity)
	}

	@Test func magnetIsTorrentOnlyAndWrongMatchIsUncertain() async throws {
		let magnet = "magnet:?xt=urn:btih:" + String(repeating: "a", count: 40)
		#expect(ExternalRelease(title: title, link: magnet, kind: .usenet, published: .now) == nil)
		let release = try #require(ExternalRelease(title: title, link: magnet, kind: .torrent, published: .now))
		let spy = Spy(Data("""
			[{"title":"Orbit+2026 & HD","magnetUrl":"\(magnet)","protocol":"torrent","mappedMovieId":8,
			  "approved":true,"rejected":false,"temporarilyRejected":false}]
			""".utf8))
		await #expect(throws: RadarrWriteError.uncertain) { try await client(spy).push(release, expectedMovieID: 7) }
		let data = try #require(await spy.requests.first?.httpBody)
		let body = try JSONDecoder().decode([String: String].self, from: data)
		#expect(body["magnetUrl"] == magnet)
		#expect(body["downloadUrl"] == nil)
	}
}

@Suite struct ReleaseGrabClientTests {
	private let report = """
		{"guid":"opaque+1","indexerId":3,"mappedMovieId":7,"title":"Orbit","indexer":"North",
		 "quality":{"quality":{"id":4,"name":"HD"},"revision":{"version":2,"real":0,"isRepack":true}},
		 "languages":[{"id":1,"name":"English"}],"downloadUrl":"private","rejected":true}
		"""

	@Test func onlyConsistentMovieMappingsSurviveInPriorityOrder() async throws {
		let raw = """
			[{"guid":"shared","indexerId":1,"mappedMovieId":7},
			 {"guid":"shared","indexerId":2,"mappedMovieId":7},
			 {"guid":"missingFirst","indexerId":1},
			 {"guid":"missingLast","indexerId":1,"mappedMovieId":7},
			 {"guid":"shared","indexerId":1,"mappedMovieId":8},
			 {"guid":"unmatched","indexerId":1},
			 {"guid":"missingFirst","indexerId":1,"mappedMovieId":8},
			 {"guid":"missingLast","indexerId":1,"mappedMovieId":null},
			 {"guid":"shared","indexerId":1,"mappedMovieId":7},
			 {"guid":"unmatched","indexerId":1},
			 {"guid":"shared","indexerId":2,"mappedMovieId":7}]
			"""
		let api = try client(Spy(Data(raw.utf8)))
		let rows = try await api.releases(.rss)
		#expect(rows.map(\.indexerId) == [2, 1])
		#expect(rows.map(\.mappedMovieId) == [7, nil])
		#expect(rows.first?.canTarget(7) == true)
		#expect(rows.last?.canTarget(8) == true)
	}

	@Test(arguments: [
		#""approved":false"#, #""approved":true,"rejected":true"#, #""approved":true,"temporarilyRejected":true"#,
		#""approved":true,"rejections":["Below cutoff"]"#, #""approved":true,"downloadAllowed":false"#,
	])
	func conflictingReviewDecisionsExcludeOnlyTheAffectedKeysInEitherOrder(_ decision: String) async throws {
		let raw = """
			[{"guid":"first","indexerId":1,"mappedMovieId":7,"approved":true},
			 {"guid":"last","indexerId":1,"mappedMovieId":7,\(decision)},
			 {"guid":"first","indexerId":2,"mappedMovieId":7,"approved":true},
			 {"guid":"first","indexerId":1,"mappedMovieId":7,\(decision)},
			 {"guid":"valid","indexerId":1,"mappedMovieId":7,"rejected":true},
			 {"guid":"last","indexerId":1,"mappedMovieId":7,"approved":true}]
			"""
		let rows = try await client(Spy(Data(raw.utf8))).releases(.movie(7))
		#expect(rows.map(\.indexerId) == [2, 1])
		#expect(rows.first?.approved == true)
		#expect(rows.last?.rejected == true)
	}

	@Test func correctionIncludesOriginalQualityAndLanguagesButNoReportMetadata() async throws {
		let row = try JSONDecoder().decode(ReleaseResult.self, from: Data(report.utf8))
		let spy = Spy { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (try #require(request.httpBody), response)
		}
		let api = try client(spy)
		try await api.grab(row, movieID: 8)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "POST")
		#expect(request.url?.path.hasSuffix("/api/v3/release") == true)
		#expect(request.url?.query == nil)
		let body = try #require(request.httpBody)
		let fields = try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
		let source = try #require(JSONSerialization.jsonObject(with: Data(report.utf8)) as? NSDictionary)
		#expect(fields.count == 6)
		#expect(fields["guid"] as? String == "opaque+1")
		#expect(fields["indexerId"] as? Int == 3)
		#expect(fields["movieId"] as? Int == 8)
		#expect(fields["shouldOverride"] as? Bool == true)
		#expect(fields["quality"] as? NSDictionary == source["quality"] as? NSDictionary)
		#expect(fields["languages"] as? NSArray == source["languages"] as? NSArray)
		try await api.grab(row, movieID: 7)
		let ordinary = try #require(await spy.requests.last?.httpBody)
		let keys = try #require(JSONSerialization.jsonObject(with: ordinary) as? [String: Any])
		#expect(Set(keys.keys) == ["guid", "indexerId", "movieId"])
	}

	@Test func invalidCorrectionNeverDispatchesAndWrongEchoIsUncertain() async throws {
		let json = #"{"guid":"sample","indexerId":3,"mappedMovieId":7}"#
		let row = try JSONDecoder().decode(ReleaseResult.self, from: Data(json.utf8))
		for status in [200, 202] {
			let echo = status == 200 ? #"{"guid":"sample","indexerId":4,"movieId":7}"# : json
			let spy = Spy(Data(echo.utf8), status: status)
			let api = try client(spy)
			for invalid in [0, Int.max, 8] {
				await #expect(throws: RadarrError.validation) { try await api.grab(row, movieID: invalid) }
			}
			await #expect(throws: RadarrWriteError.uncertain) { try await api.grab(row, movieID: 7) }
			#expect(await spy.requests.count == 1)
		}
	}
}

@Suite struct HistoryClientTests {
	@Test func pagesBothScopesWithMovieContext() async throws {
		let body = """
			{"page":2,"pageSize":3,"totalRecords":4,"records":[
			{"id":91,"movieId":7,"eventType":"movieFileDeleted","data":{"reason":"Upgrade","other":null}}]}
			"""
		let spy = Spy(Data(body.utf8))
		let api = try client(spy)
		for scope: Int? in [nil, 7] {
			let result = try await api.history(page: 2, pageSize: 3, movieID: scope)
			#expect(result.records.first?.data?.reason == "Upgrade")
			let request = try #require(await spy.requests.last)
			#expect(request.httpMethod == "GET")
			#expect(request.url?.path.hasSuffix("/api/v3/history") == true)
			let query = "includeMovie=true&sortKey=date&sortDirection=descending"
			#expect(request.url?.query == query + (scope == nil ? "" : "&movieIds=7") + "&page=2&pageSize=3")
		}
		await #expect(throws: RadarrError.invalidResponse) { try await api.history(page: 2, pageSize: 3, movieID: 8) }
	}

	@Test func failurePostsHistoryIDOnlyAndRequiresAcknowledgement() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		try await api.markFailed(historyID: 91)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "POST")
		#expect(request.url?.path.hasSuffix("/api/v3/history/failed/91") == true)
		#expect(request.url?.query == nil)
		#expect(request.httpBody == nil)
		for invalid in [0, -1, Int.max] {
			await #expect(throws: RadarrError.validation) { try await api.markFailed(historyID: invalid) }
		}
		#expect(await spy.requests.count == 1)
		for invalid in [Spy(Data("{}".utf8), status: 202), Spy(Data("[]".utf8)), Spy(Data("{\"error\":1}".utf8))] {
			await #expect(throws: RadarrWriteError.uncertain) { try await client(invalid).markFailed(historyID: 91) }
			#expect(await invalid.requests.count == 1)
		}
	}
}

@Suite struct QueueActionClientTests {
	@Test func queueOnlyNeverInheritsClientDeletionOrRedownload() async throws {
		let spy = Spy(Data())
		try await client(spy).applyQueueAction(.remove(.init()), ids: [7])
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "DELETE")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/queue/7") == true)
		#expect(request.httpBody == nil)
		#expect(request.url?.query == "removeFromClient=false&blocklist=false&skipRedownload=true&changeCategory=false")
	}

	@Test func bulkAndIndividualUseOnlyQueueIDsAndExplicitChoices() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		try await api.applyQueueAction(.grab, ids: [8])
		try await api.applyQueueAction(.grab, ids: [8, 3])
		try await api.applyQueueAction(.remove(.init(client: .category, block: .replace)), ids: [8, 3])
		try await api.applyQueueAction(.remove(.init(client: .delete, block: .block)), ids: [8, 3])
		let requests = await spy.requests
		try #require(requests.count == 4)
		#expect(requests.map(\.httpMethod) == ["POST", "POST", "DELETE", "DELETE"])
		#expect(requests[0].url?.path.hasSuffix("/queue/grab/8") == true)
		#expect(requests[0].httpBody == nil)
		#expect(requests[1].url?.path.hasSuffix("/queue/grab/bulk") == true)
		#expect(requests[1].url?.query == nil)
		for request in requests.dropFirst() {
			#expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
			let body = try JSONDecoder().decode([String: [Int]].self, from: #require(request.httpBody))
			#expect(body == ["ids": [3, 8]])
		}
		#expect(requests[2].url?.path.hasSuffix("/queue/bulk") == true)
		#expect(requests[2].url?.query == "removeFromClient=false&blocklist=true&skipRedownload=false&changeCategory=true")
		#expect(requests[3].url?.query == "removeFromClient=true&blocklist=true&skipRedownload=true&changeCategory=false")
	}

	@Test func rejectsInvalidIDsAndDoesNotReplayUncertainReplies() async throws {
		let spy = Spy(Data("{}".utf8), status: 202)
		let api = try client(spy)
		for ids: Set<Int> in [[], [0], [1, -2], [Int.max]] {
			await #expect(throws: RadarrError.validation) { try await api.applyQueueAction(.grab, ids: ids) }
		}
		await #expect(throws: RadarrWriteError.uncertain) { try await api.applyQueueAction(.grab, ids: [2]) }
		#expect(await spy.requests.count == 1)
	}
}

@Suite struct CommandClientTests {
	@Test func submitsOnlyExplicitSelectionAndReadsByID() async throws {
		let body = #"{"name":"MoviesSearch","id":42,"status":"queued","body":{"movieIds":[9,3]}}"#
		let spy = Spy(Data(body.utf8), status: 201)
		let api = try client(spy)
		let command = try await api.submit(.moviesSearch([9, 3]))
		#expect(command.status == .queued)
		#expect(try await api.command(command.id, matching: .moviesSearch([3, 9])) == command)
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["POST", "GET"])
		let post = try #require(requests.first)
		#expect(post.url?.path.hasSuffix("/radarr/api/v3/command") == true)
		#expect(post.url?.query == nil)
		#expect(post.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
		#expect(post.value(forHTTPHeaderField: "Content-Type") == "application/json")
		let payload = try JSONSerialization.jsonObject(with: #require(post.httpBody)) as? NSDictionary
		#expect(payload == ["name": "MoviesSearch", "movieIds": [3, 9]] as NSDictionary)
		#expect(requests.last?.url?.path.hasSuffix("/command/42") == true)
		#expect(requests.last?.httpBody == nil)
	}

	@Test func noInvalidSelectionOrUntrustedRouteLeavesClient() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		for ids: Set<Int> in [[], [0], [-1, 2], [Int.max]] {
			await #expect(throws: RadarrError.validation) { try await api.submit(.moviesSearch(ids)) }
		}
		await #expect(throws: RadarrError.invalidURL) { try await api.delete("../command/7") }
		await #expect(throws: RadarrError.invalidURL) {
			try await api.delete("movie/1", query: [URLQueryItem(name: "ApiKey", value: "fake")])
		}
		#expect(await spy.requests.isEmpty)
	}

	@Test(arguments: [201, 302, 404, 408, 500, 503])
	func ambiguousPostIsNeverRetried(_ status: Int) async throws {
		let spy = Spy(Data(#"{"id":42,"name":"Other","status":"queued","message":"private"}"#.utf8), status: status)
		let api = try client(spy)
		await #expect(throws: RadarrWriteError.uncertain) { try await api.submit(.moviesSearch([3])) }
		#expect(await spy.requests.count == 1)
	}

	@Test func globalScopesAreExplicitAndOmitIDs() async throws {
		let scopes: [(CommandRequest, String)] = [
			(.missingMoviesSearch, "MissingMoviesSearch"), (.cutoffUnmetMoviesSearch, "CutoffUnmetMoviesSearch"),
		]
		for (scope, name) in scopes {
			let spy = Spy(Data(#"{"id":2,"name":"\#(name)","status":"started"}"#.utf8), status: 201)
			let api = try client(spy)
			let running = try await api.submit(scope)
			await #expect(throws: RadarrError.validation) { try await api.cancel(running) }
			let calls = await spy.requests
			#expect(calls.count == 1)
			let data = try #require(calls.first?.httpBody)
			#expect(try JSONDecoder().decode([String: String].self, from: data) == ["name": name])
		}
	}

	@Test func mismatchedIDOrSelectionCannotAuthorizeCancellation() async throws {
		let body = #"{"name":"MoviesSearch","id":42,"status":"queued","body":{"movieIds":[9]}}"#
		let spy = Spy(Data(body.utf8))
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidResponse) { try await api.command(7, matching: .moviesSearch([9])) }
		await #expect(throws: RadarrWriteError.uncertain) { try await api.submit(.moviesSearch([3])) }
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "POST"])
	}

	@Test(arguments: [201, 202, 204])
	func unexpectedDeleteSuccessCannotConfirmCancellation(_ status: Int) async throws {
		let body = #"{"name":"MissingMoviesSearch","id":7,"status":"queued"}"#
		let spy = Spy { request in
			let url = try #require(request.url)
			let deleting = request.httpMethod == "DELETE"
			let response = try #require(
				HTTPURLResponse(url: url, statusCode: deleting ? status : 200, httpVersion: nil, headerFields: nil))
			return (deleting ? Data() : Data(body.utf8), response)
		}
		let api = try client(spy)
		let queued = try await api.command(7, matching: .missingMoviesSearch)
		await #expect(throws: RadarrWriteError.uncertain) { try await api.cancel(queued) }
		#expect(await spy.requests.map(\.httpMethod) == ["GET", "DELETE"])
	}

	@Test func typedUpdateAndEmptyDelete() async throws {
		let spy = Spy(Data(#"{"id":2}"#.utf8))
		let api = try client(spy)
		let updated: [String: Int] = try await api.put("movie/2", body: ["id": 2])
		#expect(updated == ["id": 2])
		#expect(await spy.requests.first?.httpMethod == "PUT")
		let empty = Spy(Data(), status: 204)
		try await client(empty).delete("movie/2")
		#expect(await empty.requests.first?.httpMethod == "DELETE")
		#expect(await empty.requests.first?.httpBody == nil)
	}
}

@Suite struct MovieAddClientTests {
	private func add(_ spy: Spy, monitor: MovieMonitor = .movieOnly, search: Bool = false) async throws -> MovieSummary {
		let source = #"{"id":91,"tmdbId":42,"title":"Harbor","year":1984,"collection":{"tmdbId":2},"path":"ignore"}"#
		let movie = try JSONDecoder().decode(LookupMovie.self, from: Data(source.utf8))
		let root = try JSONDecoder().decode(RootFolder.self, from: Data(#"{"id":3,"path":"/A + B","accessible":true}"#.utf8))
		return try await client(spy).addMovie(movie, root: root, profile: 4, tags: [8, 3],
			options: .init(availability: .inCinemas, monitor: monitor, searchForMovie: search))
	}

	@Test(arguments: MovieMonitor.allCases, [true, false])
	func oneExplicitPayload(_ monitor: MovieMonitor, _ search: Bool) async throws {
		let spy = Spy(Data(#"{"id":9,"tmdbId":42}"#.utf8), status: 201)
		let result = try await add(spy, monitor: monitor, search: search)
		#expect(result.id == 9)
		let calls = await spy.requests
		#expect(calls.map(\.httpMethod) == ["POST"])
		let request = try #require(calls.first)
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/movie") == true)
		#expect(request.url?.query == nil)
		let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
		let expected: NSDictionary = [
			"tmdbId": 42, "title": "Harbor", "year": 1984, "rootFolderPath": "/A + B",
			"qualityProfileId": 4, "tags": [3, 8], "monitored": monitor != .none, "minimumAvailability": "inCinemas",
			"addOptions": ["monitor": monitor.rawValue, "searchForMovie": search] as [String: Any],
		]
		#expect(body == expected)
	}

	@Test(arguments: [201, 202, 404, 500])
	func wrongIdentityOrUnexpectedStatusIsUncertain(_ status: Int) async throws {
		let body = status == 201 ? #"{"id":9,"tmdbId":43}"# : #"{"id":9,"tmdbId":42}"#
		let spy = Spy(Data(body.utf8), status: status)
		await #expect(throws: RadarrWriteError.uncertain) { try await add(spy) }
		#expect(await spy.requests.count == 1)
	}
}

@Suite struct MovieLookupClientTests {
	@Test func titlePreservesPunctuationAndRemakes() async throws {
		let spy = Spy(Data("""
			[{"tmdbId":42,"title":"Harbor","year":1984,"originalTitle":"Port","collection":{"tmdbId":9}},
			 {"tmdbId":43,"title":"Harbor","year":2025},{"tmdbId":42}]
			""".utf8))
		let term = "C++ & Café? #1 / 50%"
		let query = try #require(MovieLookupQuery(.title, "  \(term)\n"))
		let movies = try await client(spy).lookupMovies(query)
		#expect(movies.map(\.tmdbId) == [42, 43])
		#expect(movies.first?.originalTitle == "Port")
		#expect(movies.first?.collection?.tmdbId == 9)
		let requests = await spy.requests
		let request = try #require(requests.first)
		let url = try #require(request.url)
		#expect(request.httpMethod == "GET")
		#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
		#expect(url.path.hasSuffix("/radarr/api/v3/movie/lookup"))
		#expect(url.query?.contains("%2B%2B") == true)
		let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
		#expect(items == [URLQueryItem(name: "term", value: term)])
	}

	@Test func identifiersUseSingleResourceRoutes() async throws {
		let spy = Spy(Data(#"{"id":0,"tmdbId":42,"imdbId":"tt0000042"}"#.utf8))
		let api = try client(spy)
		let tmdb = try #require(MovieLookupQuery(.tmdb, " 42 "))
		let imdb = try #require(MovieLookupQuery(.imdb, "TT0000042"))
		#expect(try await api.lookupMovies(tmdb).first?.tmdbId == 42)
		#expect(try await api.lookupMovies(imdb).first?.tmdbId == 42)
		let urls = await spy.requests.compactMap(\.url)
		#expect(urls.map(\.lastPathComponent) == ["tmdb", "imdb"])
		#expect(urls.compactMap(\.query) == ["tmdbId=42", "imdbId=tt0000042"])
		let wrong = try #require(MovieLookupQuery(.tmdb, "43"))
		await #expect(throws: RadarrError.invalidResponse) { try await api.lookupMovies(wrong) }
	}

	@Test func malformedIDsAreNotQueries() {
		for value in ["", "-1", "+1", "0", "2147483648", "2.5", "1&x=3", "４"] {
			#expect(MovieLookupQuery(.tmdb, value) == nil)
		}
		for value in ["1234567", "tt0000000", "tt123", "tt12x4567", "tt123456789", "tt1234567?"] {
			#expect(MovieLookupQuery(.imdb, value) == nil)
		}
		#expect(MovieLookupQuery(.title, " \n") == nil)
	}

	@Test func missingIdentifierIsEmptyButFailedLibraryCheckIsNot() async throws {
		let api = try client(Spy(Data(), status: 404))
		let query = try #require(MovieLookupQuery(.imdb, "tt12345678"))
		let matches = try await api.lookupMovies(query)
		#expect(matches.isEmpty)
		await #expect(throws: RadarrError.http(404)) { try await api.libraryMovie(tmdbId: 42) }
	}

	@Test func libraryMatchRequiresOneVerifiedIdentityOrEmptyArray() async throws {
		let spy = Spy(Data(#"[{"id":9,"tmdbId":42}]"#.utf8))
		let api = try client(spy)
		#expect(try await api.libraryMovie(tmdbId: 42)?.id == 9)
		let url = await spy.requests.first?.url
		#expect(url?.lastPathComponent == "movie")
		#expect(url?.query == "tmdbId=42")
		await #expect(throws: RadarrError.invalidResponse) { try await api.libraryMovie(tmdbId: 43) }
		#expect(try await client(Spy(Data("[]".utf8))).libraryMovie(tmdbId: 42) == nil)
		for body in [#"[{"id":0,"tmdbId":42}]"#, #"[{"id":9,"tmdbId":42},{"id":10,"tmdbId":42}]"#] {
			let invalid = try client(Spy(Data(body.utf8)))
			await #expect(throws: RadarrError.invalidResponse) { try await invalid.libraryMovie(tmdbId: 42) }
		}
	}
}

@Suite struct ReleaseCalendarClientTests {
	@Test func usesCivilBoundsAndHeaderOnly() async throws {
		let spy = Spy(Data(#"[{"id":9,"digitalRelease":"2026-03-08T00:00:00Z","tags":[3]}]"#.utf8))
		let start = try Date("2026-03-08T08:00:00Z", strategy: .iso8601)
		let end = try Date("2026-03-09T07:00:00Z", strategy: .iso8601)
		let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
		let rows = try await client(spy).calendar(start..<end, timeZone: zone)
		#expect(rows.first?.digitalRelease == "2026-03-08T00:00:00Z")
		#expect(rows.first?.tags == [3])
		let requests = await spy.requests
		let request = try #require(requests.first)
		#expect(request.httpMethod == "GET")
		#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
		let url = try #require(request.url)
		#expect(url.path == "/media box/radarr/api/v3/calendar")
		#expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
			URLQueryItem(name: "start", value: "2026-03-08T00:00:00Z"),
			URLQueryItem(name: "end", value: "2026-03-09T00:00:00Z"),
			URLQueryItem(name: "unmonitored", value: "true"),
		])
	}

	@Test(arguments: [#"[{"id":0}]"#, #"[{"id":1},{"id":1}]"#, #"[{"id":2147483648}]"#])
	func rejectsAmbiguousMovieIDs(_ body: String) async throws {
		let api = try client(Spy(Data(body.utf8)))
		let start = Date(timeIntervalSince1970: 0)
		await #expect(throws: RadarrError.invalidResponse) {
			try await api.calendar(start..<start.addingTimeInterval(86400), timeZone: .gmt)
		}
	}

	@Test func tagLookup() async throws {
		let spy = Spy(Data(#"[{"id":3,"label":"Festival"}]"#.utf8))
		let tags = try await client(spy).calendarTags()
		#expect(tags.first?.label == "Festival")
		let requests = await spy.requests
		#expect(requests.first?.url?.path == "/media box/radarr/api/v3/tag")
	}
}

@Suite struct RadarrClientTests {
	@Test func wantedTargetsHonorDisabledUpgradesAndGroupedQualities() async throws {
		let raw = """
			[{"id":1,"upgradeAllowed":false,"cutoff":9,"items":[
			{"quality":{"id":4,"name":"SD"},"allowed":true},{"quality":{"id":9,"name":"HD"},"allowed":true}]},
			{"id":2,"upgradeAllowed":true,"cutoff":5,"items":[
			{"id":1001,"name":"HD Group","items":[{"quality":{"id":5,"name":"Web"}}]}]},
			{"id":3,"cutoff":7,"items":[]}]
			"""
		let spy = Spy(Data(raw.utf8))
		let profiles = try await client(spy).wantedProfiles()
		#expect(profiles.map(\.target) == ["SD", "HD Group", nil])
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "GET")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/qualityprofile") == true)
	}

	@Test(arguments: [WantedSource.missing, .cutoff])
	func wantedUsesServerOrderAndExactMonitoringFilter(_ source: WantedSource) async throws {
		let raw = #"{"page":2,"pageSize":2,"totalRecords":4,"records":[{"id":9,"qualityProfileId":4},{"id":2}]}"#
		let spy = Spy(Data(raw.utf8))
		let result = try await client(spy).wanted(source, monitored: false, page: 2, pageSize: 2)
		#expect(result.records.map(\.id) == [9, 2])
		#expect(result.records.first?.qualityProfileId == 4)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "GET")
		#expect(request.httpBody == nil)
		let path = source == .missing ? "missing" : "cutoff"
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/wanted/\(path)") == true)
		#expect(request.url?.query == "monitored=false&page=2&pageSize=2")
	}

	@Test func wantedRejectsInvalidIdentityAndUnexpectedPages() async throws {
		for raw in [
			#"{"page":1,"pageSize":2,"totalRecords":1,"records":[{"id":0}]}"#,
			#"{"page":2,"pageSize":2,"totalRecords":0,"records":null}"#,
			#"{"page":1,"pageSize":2,"totalRecords":2,"records":[{"id":4},{"id":4}]}"#,
		] {
			let api = try client(Spy(Data(raw.utf8)))
			await #expect(throws: RadarrError.invalidResponse) {
				try await api.wanted(.missing, monitored: true, page: 1, pageSize: 2)
			}
		}
	}

	@Test func releasesUseSeparateReadScopesAndIndexerQualifiedIdentity() async throws {
		let raw = """
			[{"guid":"shared","indexerId":1,"indexer":"North","title":"Orbit","quality":{"quality":{"name":"HD"}},
			 "size":5100000000,"ageMinutes":22.5,"protocol":"torrent","seeders":0,"leechers":null,
			 "languages":[{"name":"English"}],"indexerFlags":["Freeleech"],"customFormatScore":-5,
			 "customFormats":[{"name":"Stereo"}],"rejections":["Below cutoff"],"mappedMovieId":9},
			 {"guid":"shared","indexerId":2,"title":"Orbit"},{"guid":"shared","indexerId":2}]
			"""
		let spy = Spy(Data(raw.utf8))
		let api = try client(spy)
		let rows = try await api.releases(.movie(9))
		let feed = try await api.releases(.rss)
		#expect(rows.map(\.id) == feed.map(\.id))
		#expect(Set(rows.map(\.id)).count == 2)
		#expect(rows.count == 2)
		let row = try #require(rows.first)
		#expect(row.quality?.quality?.name == "HD")
		#expect(row.languages?.first?.name == "English")
		#expect(row.indexerFlags == ["Freeleech"])
		#expect(row.customFormats?.first?.name == "Stereo")
		#expect(row.customFormatScore == -5)
		#expect(row.size == 5_100_000_000)
		#expect(row.seeders == 0 && row.leechers == nil)
		#expect(row.mappedMovieId == 9)
		#expect(!String(reflecting: row.id).contains("shared"))
		for id in [0, -1, Int.max] {
			await #expect(throws: RadarrError.invalidURL) { try await api.releases(.movie(id)) }
		}
		let requests = await spy.requests
		#expect(requests.map { $0.url?.query } == ["movieId=9", nil])
		for request in requests {
			#expect(request.httpMethod == "GET")
			#expect(request.httpBody == nil)
			#expect(request.url?.path.hasSuffix("/radarr/api/v3/release") == true)
		}
	}

	@Test func releasesSkipOnlyRowsWithoutUsableGUIDs() async throws {
		let raw = #"""
			[{"guid":"first","indexerId":1,"title":"First"},
			 {"guid":null,"indexerId":1},
			 {"indexerId":1},
			 {"guid":"","indexerId":1},
			 {"guid":"  \n","indexerId":1},
			 {"guid":"last","indexerId":1,"title":"Last"}]
			"""#
		let api = try client(Spy(Data(raw.utf8)))
		let rows = try await api.releases(.movie(9))
		let feed = try await api.releases(.rss)
		#expect(rows.map(\.title) == ["First", "Last"])
		#expect(feed.map(\.id) == rows.map(\.id))
	}

	@Test func queueIncludesPendingAndUnknownMovieItems() async throws {
		let raw = """
			{"page":2,"pageSize":20,"totalRecords":22,"records":[
			{"id":-5,"movieId":7,"movie":{"id":7,"title":"Harbor"},"status":"delay","timeleft":"00:12:00"},
			{"id":8,"movieId":null,"sizeleft":2.5,"statusMessages":[{"messages":["Check match"]}]}]}
			"""
		let spy = Spy(Data(raw.utf8))
		let page = try await client(spy).queue(page: 2, pageSize: 20)
		#expect(page.records.map(\.id) == [-5, 8])
		#expect(page.records.first?.movie?.title == "Harbor")
		#expect(page.records.last?.sizeleft == 2.5)
		#expect(page.records.last?.statusMessages?.first?.messages == ["Check match"])
		let requests = await spy.requests
		#expect(requests.count == 1)
		let request = try #require(requests.first)
		#expect(request.httpMethod == "GET")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/queue") == true)
		#expect(request.url?.query == "includeUnknownMovieItems=true&includeMovie=true&page=2&pageSize=20")
	}

	@Test func detailReadsOnlyTheRequestedMovie() async throws {
		let spy = Spy { request in
			let url = try #require(request.url)
			#expect(request.httpMethod == "GET")
			#expect(request.httpBody == nil)
			#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
			let body: String
			switch url.lastPathComponent {
			case "9":
				#expect(url.path.hasSuffix("/radarr/api/v3/movie/9"))
				#expect(url.query == nil)
				body = """
					{"id":9,"runtime":113,"ratings":{"imdb":{"value":7.4}},"collection":{"tmdbId":42},
					 "images":[{"coverType":"fanart","url":"/art.jpg?h=12345678901234567890"}]}
					"""
			case "moviefile":
				body = """
					[{"id":7,"movieId":9,"size":5500000000,"edition":"Extended","path":"/demo/movie.mkv",
					  "quality":{"quality":{"name":"HD"}},"languages":[{"name":"French"}],
					  "mediaInfo":{"videoCodec":"HEVC"},"customFormats":[{"name":"HDR"}]}]
					"""
			case "credit": body = #"[{"type":"cast","personName":"Sky"},{"type":"crew","job":"Director"}]"#
			case "extrafile": body = #"[{"movieId":9,"type":"subtitle","languageTags":["en"]}]"#
			default: throw RadarrError.invalidURL
			}
			if url.lastPathComponent != "9" { #expect(url.query == "movieId=9") }
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
		let api = try client(spy)
		let movie = try await api.movie(9)
		#expect(movie.metadata.collection?.tmdbId == 42)
		#expect(movie.metadata.ratings?.imdb?.value == 7.4)
		#expect(movie.summary.fanartRevision == "12345678901234567890")
		let files = try await api.movieFiles(9)
		let file = try #require(files.first)
		#expect(file.size == 5_500_000_000)
		#expect(file.path == "/demo/movie.mkv")
		#expect(file.edition == "Extended")
		#expect(file.quality?.quality?.name == "HD")
		#expect(file.languages?.first?.name == "French")
		#expect(file.customFormats?.first?.name == "HDR")
		#expect(file.mediaInfo?.videoCodec == "HEVC")
		#expect(try await api.credits(9).last?.job == "Director")
		#expect(try await api.extraFiles(9).first?.languageTags == ["en"])
		#expect(await spy.requests.count == 4)
	}

	@Test func rejectsInvalidOrMismatchedMovieIDs() async throws {
		let spy = Spy(Data(#"[{"id":8,"movieId":8}]"#.utf8))
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) { try await api.credits(0) }
		await #expect(throws: RadarrError.invalidURL) { try await api.movie(Int.max) }
		#expect(await spy.requests.isEmpty)
		await #expect(throws: RadarrError.invalidResponse) { try await api.movieFiles(9) }
		await #expect(throws: RadarrError.invalidResponse) { try await api.extraFiles(9) }
		let other = try client(Spy(Data(#"{"id":8}"#.utf8)))
		await #expect(throws: RadarrError.invalidResponse) { try await other.movie(9) }
	}

	@Test func moviesIncludeAliasesFileAndLocalPosterRevisionInOneRequest() async throws {
		let body = """
			[{"id":9,"title":"Harbor","alternateTitles":[{"title":"Port"}],"hasFile":true,
			 "movieFile":{"size":5200000000,"quality":{"quality":{"name":"HD"}}},
			 "images":[{"coverType":"poster","url":"/MediaCover/9/poster.jpg?h=0123456789abcdef0123"}]},
			 {"id":3,"title":null,"alternateTitles":null,"hasFile":null,"movieFileId":0}]
			"""
		let spy = Spy(Data(body.utf8))
		let movies = try await client(spy).movies()
		#expect(movies.map(\.id) == [9, 3])
		#expect(movies.first?.alternateTitles?.first?.title == "Port")
		#expect(movies.first?.movieFile?.quality?.quality?.name == "HD")
		#expect(movies.first?.movieFile?.size == 5_200_000_000)
		#expect(movies.first?.posterRevision == "0123456789abcdef0123")
		#expect(movies.last?.hasFile == nil)
		let requests = await spy.requests
		#expect(requests.count == 1)
		#expect(requests.first?.url?.absoluteString == "https://local.invalid:8443/media%20box/radarr/api/v3/movie")
		#expect(requests.first?.httpMethod == "GET")
		#expect(requests.first?.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
	}

	@Test(arguments: [#"[{"id":0}]"#, #"[{"id":1},{"id":1}]"#])
	func invalidMovieIdentityRejectsTheSnapshot(_ body: String) async throws {
		let api = try client(Spy(Data(body.utf8)))
		await #expect(throws: RadarrError.invalidResponse) { try await api.movies() }
	}

	@Test func movieCoverRejectsInvalidIDsAndOversizedData() async throws {
		let spy = Spy(Data(repeating: 1, count: 8 * 1024 * 1024 + 1), type: "image/jpeg")
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) { try await api.cover(0, kind: .poster) }
		#expect(await spy.requests.isEmpty)
		await #expect(throws: RadarrError.invalidResponse) { try await api.cover(1, kind: .poster) }
	}

	@Test func coverRedirectNeverRequestsThePublicHost() async throws {
		let spy = Spy(Data(), status: 302)
		let api = try client(spy)
		await #expect(throws: RadarrError.redirect) { try await api.cover(1, kind: .fanart) }
		#expect(await spy.requests.map { $0.url?.host } == ["local.invalid"])
	}

	@Test func statusPreservesBaseAndUsesHeaderOnly() async throws {
		let spy = Spy(Data(#"{"appName":"Radarr","version":"7.1.2.11103","authentication":"future"}"#.utf8))
		let api = try client(spy)
		let status = try await api.systemStatus()
		#expect(status.appName == "Radarr")
		#expect(status.version == "7.1.2.11103")
		#expect(status.authentication == .unknown)
		let request = try #require(await spy.requests.first)
		#expect(request.url?.absoluteString == "https://local.invalid:8443/media%20box/radarr/api/v3/system/status")
		#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
		#expect(request.httpMethod == "GET")
		#expect(!String(reflecting: api).contains("synthetic"))
	}

	@Test(arguments: [
		"file:///tmp", "https://user:pass@local.invalid", "https://local.invalid/?key=x",
		"https://local.invalid/#fragment", "https://local.invalid/%2e%2e", "https://local.invalid:70000",
	])
	func rejectsUnsafeBase(address: String) throws {
		let url = try #require(URL(string: address))
		#expect(throws: RadarrError.invalidURL) { try RadarrClient(baseURL: url, apiKey: { "synthetic" }) }
	}

	@Test(arguments: ["", "a b", "a\r\nHost: other.invalid"])
	func unsafeKeyNeverLeavesClient(key: String) async throws {
		let spy = Spy(Data())
		let api = try RadarrClient(baseURL: #require(URL(string: "http://local.invalid")), apiKey: { key }, transport: spy)
		await #expect(throws: RadarrError.invalidKey) { try await api.systemStatus() }
		#expect(await spy.requests.isEmpty)
	}

	@Test(arguments: [301, 302, 307, 308, 401, 403, 400, 422, 503])
	func rejectsHTTPFailuresWithoutEchoingFields(code: Int) async throws {
		let spy = Spy(
			Data(#"[{"propertyName":"private","errorCode":"private","errorMessage":"private"}]"#.utf8), status: code)
		let api = try client(spy)
		let expected: RadarrError =
			switch code {
			case 300..<400: .redirect
			case 401, 403: .unauthorized
			case 400, 422: .validation
			default: .http(code)
			}
		await #expect(throws: expected) { try await api.systemStatus() }
		#expect(await spy.requests.count == 1)
	}

	@Test(arguments: ["https://other.invalid", "http://local.invalid:8443", "https://local.invalid:9443"])
	func rejectsChangedOrigin(address: String) async throws {
		let url = try #require(URL(string: address))
		let api = try client(Spy(Data(), finalURL: url))
		await #expect(throws: RadarrError.redirect) { try await api.systemStatus() }
	}

	@Test func malformedAndLoginResponses() async throws {
		let malformed = try client(Spy(Data("{private".utf8)))
		await #expect(throws: RadarrError.invalidResponse) { try await malformed.systemStatus() }
		let login = try client(Spy(Data("login".utf8), type: "text/html; charset=utf-8"))
		await #expect(throws: RadarrError.login) { try await login.systemStatus() }
		let markup = try client(Spy(Data("  <html>private".utf8)))
		await #expect(throws: RadarrError.login) { try await markup.systemStatus() }
	}

	@Test func transportErrorsAreRedactedExceptCancellation() async throws {
		let failed = try client(
			Spy { _ in throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "private"]) })
		await #expect(throws: RadarrError.transport) { try await failed.systemStatus() }
		let cancelled = try client(Spy { _ in throw URLError(.cancelled) })
		await #expect(throws: CancellationError.self) { try await cancelled.systemStatus() }
	}

	@Test func cancellationDuringTransportWinsOverResponse() async throws {
		let api = try client(
			Spy { request in
				withUnsafeCurrentTask { $0?.cancel() }
				return (
					Data(),
					URLResponse(url: try #require(request.url), mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
				)
			})
		let task = Task { try await api.systemStatus() }
		await #expect(throws: CancellationError.self) { try await task.value }
	}

	// Stop at the URLSession boundary, before either method can start a network task.
	private struct OfflineSession: RadarrSession {
		enum Blocked: Error, Equatable { case data, bytes }

		func data(for request: URLRequest, delegate: (any URLSessionTaskDelegate)?) async throws -> (Data, URLResponse) {
			try #require(delegate is RedirectBlocker)
			throw Blocked.data
		}

		func bytes(
			for request: URLRequest, delegate: (any URLSessionTaskDelegate)?
		) async throws -> (URLSession.AsyncBytes, URLResponse) {
			try #require(delegate is RedirectBlocker)
			throw Blocked.bytes
		}
	}

	@Test func sessionTransportBlocksRedirectsForDataAndLimitedStreams() async throws {
		let transport = SessionTransport(session: OfflineSession())
		let request = URLRequest(url: try #require(URL(string: "fixture://local.invalid/cover")))
		await #expect(throws: OfflineSession.Blocked.data) { try await transport.send(request) }
		await #expect(throws: OfflineSession.Blocked.bytes) { try await transport.send(request, limit: 16) }
	}

	@Test func redirectDelegateRefusesCredentialForwarding() async throws {
		let origin = try #require(URL(string: "https://local.invalid"))
		let response = try #require(HTTPURLResponse(url: origin, statusCode: 302, httpVersion: nil, headerFields: nil))
		let session = URLSession(configuration: .ephemeral)
		defer { session.invalidateAndCancel() }
		let task = session.dataTask(with: origin)
		var next = URLRequest(url: try #require(URL(string: "https://other.invalid")))
		next.setValue("synthetic", forHTTPHeaderField: "X-Api-Key")
		let decision: URLRequest? = await withCheckedContinuation { continuation in
			RedirectBlocker().urlSession(
				session, task: task, willPerformHTTPRedirection: response,
				newRequest: next
			) { continuation.resume(returning: $0) }
		}
		#expect(decision == nil)
	}

	@Test func cancelledKeyLookupNeverSends() async throws {
		let spy = Spy(Data())
		let api = try RadarrClient(
			baseURL: #require(URL(string: "https://local.invalid")),
			apiKey: {
				withUnsafeCurrentTask { $0?.cancel() }
				return "synthetic"
			}, transport: spy)
		let task = Task { try await api.systemStatus() }
		await #expect(throws: CancellationError.self) { try await task.value }
		#expect(await spy.requests.isEmpty)
	}

	@Test(arguments: [206, 200])
	func rejectsUnsolicitedPartialResponses(status: Int) async throws {
		// Independently exercise a bare 206 and a 200 carrying only the range header.
		let spy = Spy { request in
			let url = try #require(request.url)
			let headers = status == 200 ? ["content-range": "bytes 0-1/10"] : [:]
			let response = try #require(
				HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
			let json = request.value(forHTTPHeaderField: "Accept") == "application/json"
			return (json ? Data("[]".utf8) : Data([0xFF, 0xD8]), response)
		}
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidResponse) { try await api.binary("file") }
		await #expect(throws: RadarrError.invalidResponse) { try await api.cover(1, kind: .poster) }
		await #expect(throws: RadarrError.invalidResponse) {
			let _: [Entry] = try await api.get("movie")
		}
	}

	@Test func binaryPreservesBytesAndRejectsLogin() async throws {
		let bytes = Data([0xFF, 0xD8, 0x00, 0xFE])
		let spy = Spy(bytes, type: "image/jpeg")
		let api = try client(spy)
		let path = "mediacover/1/poster.jpg"
		let data = try await api.binary(path)
		#expect(data == bytes)
		let request = try #require(await spy.requests.first)
		#expect(request.url?.path.hasSuffix("/api/v3/mediacover/1/poster.jpg") == true)
		#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic")
		let login = try client(Spy(Data("\u{feff}  <html>private".utf8), type: "image/jpeg"))
		await #expect(throws: RadarrError.login) { try await login.binary(path) }
		let json = try client(Spy(Data("{}".utf8)))
		await #expect(throws: RadarrError.invalidResponse) { try await json.binary(path) }
	}

	@Test(arguments: [
		"https://other.invalid", "//other.invalid", "../status", "%2E%2E", "a/b?apikey=x", "a\\b", "", "a//b",
	])
	func rejectsUntrustedRoutes(path: String) async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) { try await api.binary(path) }
		#expect(await spy.requests.isEmpty)
	}

	private struct Entry: Decodable, Sendable { let id: Int }

	@Test func pagePreservesFiltersAndEnvelope() async throws {
		let spy = Spy(Data(#"{"page":2,"pageSize":1,"totalRecords":3,"records":[{"id":42}]}"#.utf8))
		let api = try client(spy)
		let page: RadarrPage<Entry> = try await api.page(
			"queue", page: 2, pageSize: 1,
			query: [URLQueryItem(name: "quality", value: "a+b & c")])
		#expect(page.page == 2)
		#expect(page.pageSize == 1)
		#expect(page.totalRecords == 3)
		#expect(page.records.map(\.id) == [42])
		let url = try #require(await spy.requests.first?.url)
		#expect(url.query == "quality=a%2Bb%20%26%20c&page=2&pageSize=1")
	}

	@Test func invalidPageDoesNotSend() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) {
			let _: RadarrPage<Entry> = try await api.page("queue", page: 0, pageSize: 1)
		}
		#expect(await spy.requests.isEmpty)
	}

	@Test func nullableRecordsProduceEmptyPage() async throws {
		let spy = Spy(Data(#"{"page":1,"pageSize":20,"totalRecords":0,"records":null}"#.utf8))
		let api = try client(spy)
		let page: RadarrPage<Entry> = try await api.page("queue", page: 1, pageSize: 20)
		#expect(page.records.isEmpty)
	}

	@Test func nonHTTPResponseIsInvalid() async throws {
		let api = try client(
			Spy { request in
				let url = try #require(request.url)
				return (Data(), URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
			})
		await #expect(throws: RadarrError.invalidResponse) { try await api.systemStatus() }
	}

	@Test func queryCannotOverrideCredentialsOrPaging() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		await #expect(throws: RadarrError.invalidURL) {
			try await api.binary("mediacover/1/poster.jpg", query: [.init(name: "ApiKey", value: "private")])
		}
		await #expect(throws: RadarrError.invalidURL) {
			let _: RadarrPage<Entry> = try await api.page(
				"queue", page: 1, pageSize: 1,
				query: [.init(name: "Page", value: "2")])
		}
		#expect(await spy.requests.isEmpty)
	}
}
