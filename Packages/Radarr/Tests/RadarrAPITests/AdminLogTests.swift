import Foundation
import Testing

@testable import RadarrAPI

private actor AdminLogSpy: RadarrTransport {
	let status: Int
	let content: Data
	private(set) var paths: [String] = []
	private(set) var limits: [Int] = []

	init(status: Int = 200, content: Data = Data("2026-01-01|Info|Example|Test".utf8)) {
		self.status = status
		self.content = content
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		paths.append(url.path)
		let listing = #"""
			[{"filename":"test.txt","contentsUrl":"https://invalid.invalid/"},{"filename":"../bad.txt"},
			{"filename":"a%2fb.txt"},{"filename":"a?x.txt"}]
			"""#
		let file = url.path.hasSuffix(".txt")
		let response = try #require(HTTPURLResponse(url: url, statusCode: file ? status : 200,
			httpVersion: nil, headerFields: ["Content-Type": file ? "text/plain" : "application/json"]))
		return (file ? content : Data(listing.utf8), response)
	}

	func send(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
		limits.append(limit)
		return try await send(request)
	}
}

@Suite struct AdminLogTests {
	private func client(_ spy: AdminLogSpy) throws -> RadarrClient {
		try RadarrClient(baseURL: #require(URL(string: "https://server.invalid/base")),
			apiKey: { UUID().uuidString }, transport: spy)
	}

	@Test(arguments: AdminLogKind.allCases)
	func listedNamesOnlyAndBoundedReads(_ kind: AdminLogKind) async throws {
		let spy = AdminLogSpy()
		let client = try client(spy)
		let files = try await client.logFiles(kind)
		#expect(files.count == 1)
		let file = try #require(files.first)
		_ = try await client.logContents(file)
		let path = "/base/api/v3/log/file" + (kind == .update ? "/update" : "")
		#expect(await spy.paths == [path, path + "/test.txt"])
		#expect(await spy.limits == [AdminLogFile.limit])
	}

	@Test func oversizedLogAndDisappearingLogCannotBeShared() async throws {
		let large = try client(AdminLogSpy(content: Data(repeating: 65, count: AdminLogFile.limit + 1)))
		let files = try await large.logFiles(.application)
		let file = try #require(files.first)
		await #expect(throws: RadarrError.invalidResponse) { try await large.logContents(file) }
		let missing = try client(AdminLogSpy(status: 404))
		await #expect(throws: RadarrError.http(404)) { try await missing.logContents(file) }
	}

	@Test func filterAndPagingStayOnTheLogEndpoint() async throws {
		struct EventSpy: RadarrTransport {
			func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
				let url = try #require(request.url)
				#expect(url.path == "/base/api/v3/log")
				let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
				#expect(query.contains(URLQueryItem(name: "level", value: "warn")))
				#expect(query.contains(URLQueryItem(name: "page", value: "2")))
				let body = #"{"page":2,"pageSize":50,"totalRecords":51,"records":[{"id":4,"level":"Error"}]}"#
				let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
				return (Data(body.utf8), response)
			}
		}
		let url = try #require(URL(string: "https://server.invalid/base"))
		let client = try RadarrClient(baseURL: url, apiKey: { UUID().uuidString }, transport: EventSpy())
		let page = try await client.events(page: 2, level: .warn)
		#expect(page.records.map(\.id) == [4])
	}

	@Test func exportNeverIncludesFreeText() async throws {
		let line = #"2026-01-01|Warn|token=synthetic|/private/example https%253A%252F%252Fhost.invalid"#
		let summary = try await AdminLogExport.summary(line)
		#expect(summary == "Radarr log • Warn: 1")
		let unsafe = try await AdminLogExport.summary("unstructured secret")
		#expect(unsafe == nil)
		let gate = AsyncStream<Void>.makeStream()
		let task = Task {
			for await _ in gate.stream { break }
			return try await AdminLogExport.summary(line)
		}
		task.cancel()
		gate.continuation.finish()
		await #expect(throws: CancellationError.self) { try await task.value }
	}
}
