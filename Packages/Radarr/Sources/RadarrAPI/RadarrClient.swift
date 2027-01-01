import Foundation

/// Deliberately excludes remote messages, field names, URLs and underlying errors.
public enum RadarrError: Error, Equatable {
	case invalidURL, invalidKey, unauthorized, redirect, login, validation, invalidResponse, transport
	case http(Int)
}

/// A request may have reached Radarr. Reconcile with reads; do not replay it.
public enum RadarrWriteError: Error, Equatable { case uncertain }

public struct RadarrClient: Sendable, CustomStringConvertible {
	private let root: URL
	private let base: URL
	private let apiKey: @Sendable () async throws -> String
	private let transport: any RadarrTransport
	package var authorizeWrite: (@MainActor @Sendable () -> Bool)?

	public var description: String { "RadarrClient(redacted)" }

	/// Supply the installation root, including any reverse-proxy path but not /api/v3.
	public init(
		baseURL: URL, apiKey: @escaping @Sendable () async throws -> String,
		transport: (any RadarrTransport)? = nil
	) throws {
		guard baseURL.baseURL == nil, ["https", "http"].contains(baseURL.scheme?.lowercased()),
			baseURL.host?.isEmpty == false, baseURL.user == nil, baseURL.password == nil,
			baseURL.query == nil, baseURL.fragment == nil, (1...65535).contains(baseURL.port ?? 80),
			!baseURL.path(percentEncoded: false).split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
		else { throw RadarrError.invalidURL }
		root = baseURL
		base = baseURL.appending(path: "api/v3", directoryHint: .isDirectory)
		self.apiKey = apiKey
		self.transport = transport ?? SessionTransport()
	}

	public func systemStatus() async throws -> SystemStatus {
		try await get("system/status")
	}

	public enum CoverKind: String, Sendable { case poster, fanart }

	/// Never accept an artwork URL, filename or revision as an authenticated destination.
	public func cover(_ movieID: Int, kind: CoverKind) async throws -> Data {
		guard movieID > 0, Int32(exactly: movieID) != nil else { throw RadarrError.invalidURL }
		let url = try endpoint("mediacover/\(movieID)/\(kind.rawValue).jpg", query: [])
		return try await request(url, accept: "*/*", limit: 8 * 1024 * 1024)
	}

	/// Routes are relative to api/v3, never absolute URLs or pre-encoded paths.
	private func endpoint(_ path: String, query: [URLQueryItem]) throws -> URL {
		let segments = path.split(separator: "/", omittingEmptySubsequences: false)
		guard !path.isEmpty, segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
			path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._~/".contains($0)) }),
			!query.contains(where: { $0.name.lowercased() == "apikey" }),
			var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)
		else { throw RadarrError.invalidURL }
		if !query.isEmpty {
			parts.queryItems = query
			// ASP.NET interprets an unescaped plus as a space.
			parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
		}
		guard let url = parts.url else { throw RadarrError.invalidURL }
		return url
	}

	public func binary(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
		try await request(endpoint(path, query: query), accept: "*/*")
	}

	public func get<Value: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> Value {
		let data = try await request(endpoint(path, query: query), accept: "application/json")
		let result = try? JSONDecoder().decode(Value.self, from: data)
		try Task.checkCancellation()
		guard let result else { throw RadarrError.invalidResponse }
		return result
	}

	// Keep arbitrary write paths internal. Feature extensions expose only typed operations.
	func post<Body: Encodable & Sendable, Value: Decodable & Sendable>(
		_ path: String, query: [URLQueryItem] = [], body: Body, expectedStatus: Int? = nil
	) async throws -> Value {
		try await write(.post, path, query, body, expectedStatuses: expectedStatus.map { [$0] })
	}

	func put<Body: Encodable & Sendable, Value: Decodable & Sendable>(
		_ path: String, query: [URLQueryItem] = [], body: Body, expectedStatus: Int? = nil
	) async throws -> Value {
		try await write(.put, path, query, body, expectedStatuses: expectedStatus.map { [$0] })
	}

	// Bulk editors return resource arrays with 202 on Radarr 6 and 200 on Radarr 7.
	enum BulkEditor: String {
		case formats = "customformat/bulk"
		case movies = "movie/editor", collections = "collection", qualitySizes = "qualitydefinition/update"
	}

	func putBulk<Body: Encodable & Sendable, Resource: Decodable & Sendable>(
		_ editor: BulkEditor, body: Body
	) async throws -> [Resource] {
		try await write(.put, editor.rawValue, [], body, expectedStatuses: [200, 202])
	}

	func deleteFormats(_ ids: Set<Int>) async throws {
		guard !ids.isEmpty, ids.allSatisfy(validID) else { throw RadarrError.validation }
		let reply: [String: String] = try await write(
			.delete, "customformat/bulk", [], ["ids": ids.sorted()], expectedStatuses: [200])
		guard reply.isEmpty else { throw RadarrWriteError.uncertain }
	}

	func delete(_ path: String, query: [URLQueryItem] = [], expectedStatus: Int? = nil) async throws {
		_ = try await request(
			endpoint(path, query: query), accept: "application/json", method: .delete,
			expectedStatuses: expectedStatus.map { [$0] })
	}

	/// MovieController returns bare Ok(); MovieEditorController returns Ok(new { }).
	public func removeMovies(_ ids: Set<Int>, deleteFiles: Bool, addImportExclusion: Bool) async throws {
		try await removeMovies(ids, deleteFiles: deleteFiles, addImportExclusion: addImportExclusion, review: nil)
	}

	package func removeMovies(
		_ ids: Set<Int>, deleteFiles: Bool, addImportExclusion: Bool,
		review: (@Sendable ([MovieSummary]) async throws -> Void)?
	) async throws {
		guard let first = ids.first, ids.allSatisfy(validID) else { throw RadarrError.validation }
		if deleteFiles || review != nil {
			let library = try await movies()
			try await review?(library)
			if deleteFiles {
				let roots = try await rootFolders()
				try MovieSummary.validateDeletion(ids, library: library, roots: roots)
				// The selection or connection may have changed during the root read.
				try await review?(library)
			}
		}
		try Task.checkCancellation()
		if ids.count == 1 {
			let flags = [
				URLQueryItem(name: "deleteFiles", value: String(deleteFiles)),
				URLQueryItem(name: "addImportExclusion", value: String(addImportExclusion)),
			]
			let reply = try await request(
				endpoint("movie/\(first)", query: flags), accept: "application/json", method: .delete, expectedStatuses: [200])
			guard reply.isEmpty else { throw RadarrWriteError.uncertain }
		} else {
			struct Removal: Encodable, Sendable {
				let movieIds: [Int]
				let deleteFiles, addImportExclusion: Bool
			}
			let body = Removal(movieIds: ids.sorted(), deleteFiles: deleteFiles, addImportExclusion: addImportExclusion)
			let reply: [String: String] = try await write(.delete, "movie/editor", [], body, expectedStatuses: [200])
			guard reply.isEmpty else { throw RadarrWriteError.uncertain }
		}
	}

	// The bulk controller uses the first file's movie for every deletion.
	package func deleteFiles(_ files: [MovieFile]) async throws {
		let ids = Set(files.compactMap(\.id))
		guard let movie = files.first?.movieId, validID(movie), files.allSatisfy({ $0.movieId == movie }),
			ids.count == files.count, let first = ids.first, ids.allSatisfy(validID) else { throw RadarrError.validation }
		if ids.count == 1 {
			try await delete("moviefile/\(first)", expectedStatus: 200)
		} else {
			let body = ["movieFileIds": ids.sorted()]
			do {
				let reply: [String: String] = try await write(.delete, "moviefile/bulk", [], body, expectedStatuses: [200])
				guard reply.isEmpty else { throw RadarrWriteError.uncertain }
			} catch RadarrError.http(409) {
				// Earlier files may already be gone when a later deletion conflicts.
				throw RadarrWriteError.uncertain
			}
		}
	}

	public func removeBlocklistEntries(_ ids: Set<Int>) async throws {
		guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 && Int32(exactly: $0) != nil }) else {
			throw RadarrError.validation
		}
		let url = try endpoint("blocklist/bulk", query: [])
		let body = try JSONEncoder().encode(["ids": ids.sorted()])
		let data = try await request(url, accept: "application/json", method: .delete, body: body, expectedStatuses: [200])
		guard (try? JSONDecoder().decode([String: String].self, from: data))?.isEmpty == true else {
			throw RadarrWriteError.uncertain
		}
	}

	/// HistoryController returns exactly HTTP 200 and an empty JSON object.
	public func markFailed(historyID: Int) async throws {
		guard historyID > 0, Int32(exactly: historyID) != nil else { throw RadarrError.validation }
		let url = try endpoint("history/failed/\(historyID)", query: [])
		let data = try await request(url, accept: "application/json", method: .post, expectedStatuses: [200])
		guard (try? JSONDecoder().decode([String: String].self, from: data))?.isEmpty == true else {
			throw RadarrWriteError.uncertain
		}
	}

	/// Queue actions return Ok() or an empty object, never a per-entry result.
	public func applyQueueAction(_ action: QueueAction, ids: Set<Int>) async throws {
		guard let first = ids.first, ids.allSatisfy({ $0 > 0 && Int32(exactly: $0) != nil }) else {
			throw RadarrError.validation
		}
		let route = action == .grab ? "queue/grab/" : "queue/"
		let target = ids.count == 1 ? String(first) : "bulk"
		let body: Data? = ids.count == 1 ? nil : try JSONEncoder().encode(["ids": ids.sorted()])
		let reply = try await request(
			endpoint(route + target, query: action.flags), accept: "application/json",
			method: action == .grab ? .post : .delete, body: body, expectedStatuses: [200])
		guard reply.isEmpty || (try? JSONDecoder().decode([String: String].self, from: reply))?.isEmpty == true else {
			throw RadarrWriteError.uncertain
		}
	}

	// v6 returns the literal {} (sometimes JSON string encoded); v7 returns NoContent.
	package func testProvider(_ resource: ProviderResource, kind: ProviderKind) async throws {
		try await testProviderResource(resource, route: kind.rawValue)
	}

	func testProviderResource(_ resource: ProviderResource, route: String) async throws {
		let url = try endpoint(route + "/test", query: [])
		guard let body = try? JSONEncoder().encode(resource) else { throw RadarrError.validation }
		_ = try await request(url, accept: "application/json", method: .post,
			body: body, expectedStatuses: [200, 204], providerReply: .single)
	}

	package func testAllProviders(_ kind: ProviderKind) async throws -> [ProviderResult] {
		let url = try endpoint(kind.rawValue + "/testall", query: [])
		let reply = try await request(url, accept: "application/json", method: .post,
			expectedStatuses: [200, 400], providerReply: .all)
		guard let rows = try? JSONDecoder().decode([ProviderResult].self, from: reply),
			Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ validID($0.id) }) else {
			throw RadarrWriteError.uncertain
		}
		return rows
	}

	private enum Method: String { case get = "GET", post = "POST", put = "PUT", delete = "DELETE" }

	private func write<Body: Encodable, Value: Decodable>(
		_ method: Method, _ path: String, _ query: [URLQueryItem], _ body: Body, expectedStatuses: Set<Int>?
	) async throws -> Value {
		guard let json = try? JSONEncoder().encode(body) else { throw RadarrError.validation }
		let data = try await request(endpoint(path, query: query), accept: "application/json", method: method, body: json,
			expectedStatuses: expectedStatuses)
		guard let value = try? JSONDecoder().decode(Value.self, from: data) else { throw RadarrWriteError.uncertain }
		return value
	}

	public func observeEvents(_ receive: @Sendable (RadarrEvent) async -> Void) async throws {
		guard let events = transport as? any RadarrEventTransport else { throw RadarrError.transport }
		var parts = URLComponents(url: root.appending(path: "signalr/messages"), resolvingAgainstBaseURL: false)
		parts?.scheme = root.scheme?.lowercased() == "https" ? "wss" : "ws"
		guard let url = parts?.url else { throw RadarrError.invalidURL }
		var request = URLRequest(url: url, timeoutInterval: 12)
		request.setValue(try await credential(), forHTTPHeaderField: "X-Api-Key")
		try await events.listen(request, receive: receive)
	}

	private func credential() async throws -> String {
		try Task.checkCancellation()
		let key: String
		do { key = try await apiKey() } catch {
			try Self.checkCancellation(error)
			throw RadarrError.invalidKey
		}
		try Task.checkCancellation()
		guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw RadarrError.invalidKey }
		return key
	}

	// Check and hand off in the same actor turn, after credential resolution. Only errors
	// from the transport itself can represent a write with an unknown outcome.
	@MainActor private func dispatchWrite(_ request: URLRequest) async throws -> (Data, URLResponse) {
		try Task.checkCancellation()
		guard authorizeWrite?() != false else { throw CancellationError() }
		do { return try await transport.send(request) } catch { throw RadarrWriteError.uncertain }
	}

	private func request(
		_ url: URL, accept: String, limit: Int? = nil, method: Method = .get, body: Data? = nil,
		contentType: String = "application/json", expectedStatuses: Set<Int>? = nil, providerReply: ProviderReply? = nil
	) async throws -> Data {
		let key = try await credential()
		var request = URLRequest(url: url)
		request.httpMethod = method.rawValue
		if let body {
			request.httpBody = body
			request.setValue(contentType, forHTTPHeaderField: "Content-Type")
		}
		request.setValue(key, forHTTPHeaderField: "X-Api-Key")
		request.setValue(accept, forHTTPHeaderField: "Accept")
		let data: Data
		let response: URLResponse
		try Task.checkCancellation()
		if method != .get {
			(data, response) = try await dispatchWrite(request)
			// Preserve an authoritative reply even if the caller cancelled after dispatch.
			do {
				if let providerReply, let http = response as? HTTPURLResponse, http.url == url,
					expectedStatuses?.contains(http.statusCode) == true {
					try providerReply.check(data, response: http)
					// Only a typed mixed test result can make a 400 useful to the caller.
					if http.statusCode == 400 { return data }
				}
				let validated = try Self.validate(data, response: response, url: url, binary: false)
				if let expectedStatuses, let http = response as? HTTPURLResponse, !expectedStatuses.contains(http.statusCode) {
					throw RadarrWriteError.uncertain
				}
				return validated
			} catch let error as RadarrError {
				switch error {
				case .validation, .unauthorized, .http(404), .http(405), .http(409), .http(429): throw error
				default: throw RadarrWriteError.uncertain
				}
			}
		}
		do {
			if let limit {
				(data, response) = try await transport.send(request, limit: limit)
			} else {
				(data, response) = try await transport.send(request)
			}
		} catch {
			try Self.checkCancellation(error)
			if (error as? URLError)?.code == .dataLengthExceedsMaximum { throw RadarrError.invalidResponse }
			throw RadarrError.transport
		}
		try Task.checkCancellation()
		if let limit, data.count > limit { throw RadarrError.invalidResponse }
		return try Self.validate(data, response: response, url: url, binary: accept == "*/*")
	}

	private static func validate(_ data: Data, response: URLResponse, url: URL, binary: Bool) throws -> Data {
		guard let http = response as? HTTPURLResponse else { throw RadarrError.invalidResponse }
		guard http.url == url else { throw RadarrError.redirect }
		switch http.statusCode {
		case 200..<300:
			// These requests never ask for ranges, even when downloading artwork.
			guard http.statusCode != 206, http.value(forHTTPHeaderField: "Content-Range") == nil else {
				throw RadarrError.invalidResponse
			}
			let content = data.dropFirst(data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
			let first = content.first { ![9, 10, 13, 32].contains($0) }
			guard http.mimeType != "text/html", http.mimeType != "application/xhtml+xml", first != UInt8(ascii: "<")
			else { throw RadarrError.login }
			if binary {
				let mime = http.mimeType ?? ""
				guard !data.isEmpty, mime != "application/json", !mime.hasSuffix("+json"), !mime.hasPrefix("text/")
				else { throw RadarrError.invalidResponse }
			}
			return data
		case 300..<400: throw RadarrError.redirect
		case 401, 403: throw RadarrError.unauthorized
		case 400, 422: throw RadarrError.validation
		default: throw RadarrError.http(http.statusCode)
		}
	}

	package func removeProviders(_ ids: Set<Int>, kind: ProviderKind) async throws {
		guard kind != .notification, !ids.isEmpty, ids.allSatisfy(validID) else { throw RadarrError.validation }
		let data = try JSONEncoder().encode(["ids": ids.sorted()])
		_ = try await request(
			endpoint(kind.rawValue + "/bulk", query: []), accept: "application/json", method: .delete,
			body: data, expectedStatuses: [200])
	}

	func adminLogData(_ path: String, limit: Int) async throws -> Data {
		try await request(endpoint(path, query: []), accept: "text/plain", limit: limit)
	}

	func adminPost(_ path: String) async throws {
		let data = try await request(endpoint(path, query: []), accept: "application/json", method: .post)
		if path.hasPrefix("system/backup/restore/") { try checkRestore(data) }
	}

	private func checkRestore(_ data: Data) throws {
		struct Reply: Decodable { let restartRequired: Bool }
		guard (try? JSONDecoder().decode(Reply.self, from: data))?.restartRequired == true else {
			throw RadarrWriteError.uncertain
		}
	}

	func uploadBackup(_ data: Data) async throws {
		guard data.starts(with: [80, 75, 3, 4]), data.count <= 128 * 1024 * 1024 else { throw RadarrError.validation }
		let boundary = UUID().uuidString
		let disposition = "Content-Disposition: form-data; name=\"file\"; filename=\"backup.zip\""
		var body = Data("--\(boundary)\r\n\(disposition)\r\nContent-Type: application/zip\r\n\r\n".utf8)
		body.append(data)
		body.append(Data("\r\n--\(boundary)--\r\n".utf8))
		let reply = try await request(
			endpoint("system/backup/restore/upload", query: []), accept: "application/json", method: .post,
			body: body, contentType: "multipart/form-data; boundary=\(boundary)")
		try checkRestore(reply)
	}

	func downloadBackup(_ path: String) async throws -> Data {
		let parts = path.split(separator: "/", omittingEmptySubsequences: false)
		guard parts.count == 4, parts[0].isEmpty, parts[1] == "backup", !parts[2].isEmpty,
			parts[2].allSatisfy({ $0.isASCII && $0.isLetter }), parts[3].hasSuffix(".zip"),
			!parts[3].hasPrefix("."), parts[3].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_. ".contains($0)) })
		else { throw RadarrError.invalidURL }
		let url = root.appending(path: String(path.dropFirst()), directoryHint: .notDirectory)
		let data = try await request(url, accept: "*/*", limit: 128 * 1024 * 1024)
		guard data.starts(with: [80, 75, 3, 4]) else { throw RadarrError.invalidResponse }
		return data
	}

	private static func checkCancellation(_ error: any Error) throws {
		if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
			throw CancellationError()
		}
	}
}
