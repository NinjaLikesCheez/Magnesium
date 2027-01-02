import Foundation

public enum TautulliError: Error, Hashable {
	case invalidConnection, tls, http(Int), proxy, rejected, malformed, unreachable, plexOffline
}

public struct Connection: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
	public let address: String
	public let apiKey: String
	public let headers: [String: String]
	public var description: String { "Tautulli connection (private)" }
	public var debugDescription: String { description }

	public init(address: String, apiKey: String, headers: [String: String] = [:]) throws {
		guard let parts = URLComponents(string: address, encodingInvalidCharacters: false),
			["https", "http"].contains(parts.scheme?.lowercased()), parts.host?.isEmpty == false,
			parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
			parts.url != nil, (1...65535).contains(parts.port ?? 443),
			!apiKey.isEmpty, apiKey.utf8.allSatisfy({ (33...126).contains($0) })
		else { throw TautulliError.invalidConnection }
		var reserved: Set<String> = [
			"host", "x-api-key", "connection", "cookie", "content-length", "transfer-encoding", "proxy-authorization",
			"upgrade", "te", "trailer", "x-http-method-override", "x-forwarded-host", "forwarded",
		]
		for (key, value) in headers {
			guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
				reserved.insert(key.lowercased()).inserted, !value.isEmpty,
				value.utf8.allSatisfy({ (32...126).contains($0) })
			else { throw TautulliError.invalidConnection }
		}
		self.address = address
		self.apiKey = apiKey
		self.headers = headers
	}

	public init(from decoder: Decoder) throws {
		let values = try decoder.container(keyedBy: CodingKeys.self)
		try self.init(
			address: values.decode(String.self, forKey: .address), apiKey: values.decode(String.self, forKey: .apiKey),
			headers: values.decode([String: String].self, forKey: .headers))
	}
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

private struct Envelope<Value: Decodable>: Decodable {
	enum Keys: String, CodingKey { case response, result, data }
	let data: Value
	init(from decoder: Decoder) throws {
		let root = try decoder.container(keyedBy: Keys.self)
		let response = try root.nestedContainer(keyedBy: Keys.self, forKey: .response)
		guard try response.decode(String.self, forKey: .result) == "success" else { throw TautulliError.rejected }
		data = try response.decode(Value.self, forKey: .data)
	}
}

public struct TautulliClient: Sendable {
	typealias Transport = @MainActor @Sendable (URLRequest) async throws -> (Data, URLResponse)
	struct AuthorizationExpired: Error {}

	@MainActor private func dispatch(_ request: URLRequest, authorized: @MainActor () -> Bool) async throws -> (
		Data, URLResponse
	) {
		guard !Task.isCancelled, authorized() else { throw AuthorizationExpired() }
		return try await send(request)
	}
	let connection: Connection
	private let send: Transport

	public init(connection: Connection) {
		let config = URLSessionConfiguration.ephemeral
		config.urlCache = nil
		config.httpCookieStorage = nil
		config.urlCredentialStorage = nil
		config.timeoutIntervalForResource = 20
		let session = URLSession(configuration: config)
		self.init(connection: connection) { try await session.data(for: $0, delegate: NoRedirect()) }
	}

	init(connection: Connection, send: @escaping Transport) {
		self.connection = connection
		self.send = send
	}

	func request<T: Decodable & Sendable>(
		_ command: String, parameters: [String: String] = [:], post: Bool = false,
		authorized: @MainActor () -> Bool = { true }
	) async throws -> T {
		let (value, _): (T, HTTPURLResponse) = try await response(
			command, parameters: parameters, post: post, authorized: authorized)
		return value
	}

	func response<T: Decodable & Sendable>(
		_ command: String, parameters: [String: String] = [:], post: Bool = false,
		authorized: @MainActor () -> Bool = { true }
	) async throws -> (T, HTTPURLResponse) {
		try Task.checkCancellation()
		guard let base = URL(string: connection.address),
			var parts = URLComponents(url: base.appending(path: "api/v2"), resolvingAgainstBaseURL: false)
		else { throw TautulliError.invalidConnection }
		let items = parameters.map { URLQueryItem(name: $0, value: $1) }
		parts.queryItems = [URLQueryItem(name: "cmd", value: command)] + items
		parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
		let form = parts.percentEncodedQuery
		if post { parts.query = nil }
		guard let url = parts.url else { throw TautulliError.invalidConnection }
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
		request.allHTTPHeaderFields = connection.headers
		if post {
			request.httpMethod = "POST"
			request.httpBody = form.map { Data($0.utf8) }
			request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
		}
		request.setValue(connection.apiKey, forHTTPHeaderField: "X-Api-Key")
		do {
			let (bytes, response) = try await dispatch(request, authorized: authorized)
			try Task.checkCancellation()
			guard let http = response as? HTTPURLResponse else { throw TautulliError.malformed }
			guard (200..<300).contains(http.statusCode) else { throw TautulliError.http(http.statusCode) }
			if http.mimeType == "text/html" || bytes.first(where: { $0 > 32 }) == 60 { throw TautulliError.proxy }
			return (try JSONDecoder().decode(Envelope<T>.self, from: bytes).data, http)
		} catch let error as AuthorizationExpired {
			if post { throw error }
			throw CancellationError()
		} catch is CancellationError {
			throw CancellationError()
		} catch let error as TautulliError {
			throw error
		} catch is DecodingError {
			throw TautulliError.malformed
		} catch let error as URLError {
			if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
			if (-1206 ... -1200).contains(error.errorCode) { throw TautulliError.tls }
			throw TautulliError.unreachable
		} catch {
			throw TautulliError.unreachable
		}
	}
}
