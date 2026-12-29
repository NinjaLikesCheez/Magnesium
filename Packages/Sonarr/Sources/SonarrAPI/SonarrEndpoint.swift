import Foundation

/// Wire types for the stable API. App-specific projections live alongside their features.
public enum SonarrV3 {
	static func integer(_ value: Int) throws -> Int32 {
		guard let number = Int32(exactly: value) else { throw Failure.path }
		return number
	}

	static func date(_ string: String) throws -> Date {
		if let date = try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
			return date
		}
		return try Date(string, strategy: .iso8601)
	}

	static func timestamp(_ date: Date) -> String {
		date.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
	}
}

// Only JSON resources may be sent through the internal lossless-edit adapter.
protocol SonarrResource: Codable, Sendable {}
extension Array: SonarrResource where Element: SonarrResource {}

/// The generated factories bind each route to its arguments, request body and response.
/// Never means no request body. Data is used for replies without a documented JSON schema.
public struct SonarrEndpoint<Body: Encodable & Sendable, Response: Decodable & Sendable>: Sendable {
	let method: HTTPMethod
	let route: Route
	let arguments: [Argument]

	init(_ method: HTTPMethod, _ route: Route, _ arguments: [Argument] = []) {
		self.method = method
		self.route = route
		self.arguments = arguments
	}

	enum HTTPMethod: String, Sendable {
		case get = "GET", head = "HEAD", post = "POST", put = "PUT", delete = "DELETE"
	}

	enum Route: Sendable {
		case v3([Segment]), api, ping, calendarFeed

		var path: String {
			get throws {
				switch self {
				case .v3(let segments): return try "api/v3/" + segments.map { try $0.component }.joined(separator: "/")
				case .api: return "api"
				case .ping: return "ping"
				case .calendarFeed: return "feed/v3/calendar/sonarr.ics"
				}
			}
		}
	}

	enum Segment: ExpressibleByStringLiteral, Sendable {
		case id(Int), value(String)

		init(stringLiteral value: String) { self = .value(value) }

		var component: String {
			get throws {
				switch self {
				case .id(let id): return try String(SonarrV3.integer(id))
				case .value(let value):
					let forbidden = CharacterSet(charactersIn: "/\\%:?#").union(.controlCharacters).union(.newlines)
					guard !value.isEmpty, value != ".", !value.contains(".."),
						value.rangeOfCharacter(from: forbidden) == nil
					else { throw Failure.path }
					return value
				}
			}
		}
	}

	enum Argument: Sendable {
		case text(String, String?), texts(String, [String]?)
		case integer(String, Int?), integers(String, [Int]?)
		case flag(String, Bool?), date(String, Date?)

		func items() throws -> [URLQueryItem] {
			switch self {
			case .text(let name, let value): return value.map { [URLQueryItem(name: name, value: $0)] } ?? []
			case .texts(let name, let values): return (values ?? []).map { URLQueryItem(name: name, value: $0) }
			case .integer(let name, let value): return try Self.integers(name, value.map { [$0] }).items()
			case .integers(let name, let values):
				return try (values ?? []).map { URLQueryItem(name: name, value: String(try SonarrV3.integer($0))) }
			case .flag(let name, let value): return try Self.text(name, value.map(String.init)).items()
			case .date(let name, let value): return try Self.text(name, value.map(SonarrV3.timestamp)).items()
			}
		}
	}

	func url(relativeTo base: URL) throws -> URL {
		let target = try base.appending(path: route.path)
		let items = try arguments.flatMap { try $0.items() }
		return try target.withSonarrQuery(items)
	}

	func response(from data: Data) throws -> Response {
		if let bytes = data as? Response { return bytes }
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .custom { decoder in
			try SonarrV3.date(decoder.singleValueContainer().decode(String.self))
		}
		guard let value = try? decoder.decode(Response.self, from: data) else { throw Failure.invalidResponse }
		return value
	}
}

extension URL {
	func withSonarrQuery(_ items: [URLQueryItem]) throws -> URL {
		guard !items.isEmpty else { return self }
		guard !items.contains(where: { $0.name.lowercased() == "apikey" }),
			var parts = URLComponents(url: self, resolvingAgainstBaseURL: false)
		else { throw Failure.path }
		parts.queryItems = items
		// ASP.NET reads unescaped plus signs in query values as spaces.
		parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
		guard let url = parts.url else { throw Failure.path }
		return url
	}
}
