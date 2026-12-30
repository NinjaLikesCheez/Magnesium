import Foundation

/// Deliberately excludes remote messages, field names, URLs and underlying errors.
public enum RadarrError: Error, Equatable {
	case invalidURL, invalidKey, unauthorized, redirect, login, validation, invalidResponse, transport
	case http(Int)
}

public struct RadarrClient: Sendable, CustomStringConvertible {
	private let base: URL
	private let apiKey: @Sendable () async throws -> String
	private let transport: any RadarrTransport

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
		base = baseURL.appending(path: "api/v3", directoryHint: .isDirectory)
		self.apiKey = apiKey
		self.transport = transport ?? SessionTransport()
	}

	public func systemStatus() async throws -> SystemStatus {
		try await get("system/status")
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

	private func request(_ url: URL, accept: String) async throws -> Data {
		try Task.checkCancellation()
		let key: String
		do { key = try await apiKey() } catch {
			try Self.checkCancellation(error)
			throw RadarrError.invalidKey
		}
		try Task.checkCancellation()
		guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw RadarrError.invalidKey }
		var request = URLRequest(url: url)
		request.setValue(key, forHTTPHeaderField: "X-Api-Key")
		request.setValue(accept, forHTTPHeaderField: "Accept")
		let data: Data
		let response: URLResponse
		do { (data, response) = try await transport.send(request) } catch {
			try Self.checkCancellation(error)
			throw RadarrError.transport
		}
		try Task.checkCancellation()
		return try Self.validate(data, response: response, url: url, binary: accept == "*/*")
	}

	private static func validate(_ data: Data, response: URLResponse, url: URL, binary: Bool) throws -> Data {
		guard let http = response as? HTTPURLResponse else { throw RadarrError.invalidResponse }
		guard http.url == url else { throw RadarrError.redirect }
		switch http.statusCode {
		case 200..<300:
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

	private static func checkCancellation(_ error: any Error) throws {
		if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
			throw CancellationError()
		}
	}
}
