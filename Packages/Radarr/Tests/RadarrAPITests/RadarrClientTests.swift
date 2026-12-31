import Foundation
import Testing

@testable import RadarrAPI

private actor Spy: RadarrTransport {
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

private func client(_ spy: Spy) throws -> RadarrClient {
	try RadarrClient(
		baseURL: #require(URL(string: "https://local.invalid:8443/media%20box/radarr/")),
		apiKey: { "synthetic" }, transport: spy)
}

@Suite struct RadarrClientTests {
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
