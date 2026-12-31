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
