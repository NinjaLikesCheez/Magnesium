import Foundation
import RadarrAPI
import Testing
import UIKit

enum LibraryFixture: String, CaseIterable {
	case amber, blue

	var address: String { "https://\(rawValue).invalid" }
	var version: String { self == .amber ? "6.4.4.10685" : "7.1.2.11103" }
	var title: String { self == .amber ? "Solar Orchard" : "Lunar Harbour" }
	var cast: String { self == .amber ? "River" : "Sky" }
	var width: Int { self == .amber ? 240 : 320 }

	@MainActor func artwork(poster: Bool) -> Data {
		let size = poster ? CGSize(width: width, height: width * 3 / 2) : CGSize(width: 720, height: 360)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
			(self == .amber ? UIColor.systemOrange : UIColor.systemBlue).setFill()
			context.fill(CGRect(origin: .zero, size: size))
			UIColor.white.withAlphaComponent(0.7).setFill()
			let radius = size.width / 4
			context.cgContext.fillEllipse(in: CGRect(x: radius, y: 60, width: radius * 2, height: radius * 2))
		}
	}
}

/// One transport per installation, bound independently of the address and credential loaded by the session.
@MainActor final class JourneyTransport: RadarrTransport {
	enum Route: String, CaseIterable {
		case status = "/api/v3/system/status"
		case movies = "/api/v3/movie"
		case movie = "/api/v3/movie/7"
		case files = "/api/v3/moviefile"
		case extras = "/api/v3/extrafile"
		case credits = "/api/v3/credit"
		case poster = "/api/v3/mediacover/7/poster.jpg"
		case fanart = "/api/v3/mediacover/7/fanart.jpg"

		var query: String? {
			switch self {
			case .files, .extras, .credits: "movieId=7"
			default: nil
			}
		}
	}

	let fixture: LibraryFixture
	let secret = UUID().uuidString
	private(set) var audit: [String] = []
	private var rejected = false
	private var failExtras: Bool
	var offline = false
	var holdNextMovie = false
	private var pending: CheckedContinuation<Void, Never>?
	var waiting: Bool { pending != nil }
	private(set) var cancelled = false

	init(_ fixture: LibraryFixture) {
		self.fixture = fixture
		failExtras = fixture == .amber
	}

	func route(_ request: URLRequest) -> Route? {
		guard request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
			let url = request.url, let route = Route(rawValue: url.path),
			url.absoluteString == fixture.address + route.rawValue + (route.query.map { "?" + $0 } ?? ""),
			request.value(forHTTPHeaderField: "X-Api-Key") == secret,
			request.allHTTPHeaderFields?.keys.allSatisfy({ ["accept", "x-api-key"].contains($0.lowercased()) }) == true,
			request.value(forHTTPHeaderField: "Accept") == (route == .poster || route == .fanart ? "*/*" : "application/json")
		else { return nil }
		return route
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		guard let route = route(request), let url = request.url else {
			rejected = true
			Issue.record("Rejected mutation, credential crossover or unexpected request")
			throw URLError(.badURL)
		}
		// Never retain or interpolate arbitrary request fields, even on failure.
		audit.append("GET " + route.rawValue)
		if offline { throw URLError(.notConnectedToInternet) }
		if route == .movie && holdNextMovie {
			holdNextMovie = false
			await withTaskCancellationHandler {
				await withCheckedContinuation { pending = $0 }
			} onCancel: {
				Task { @MainActor in self.cancelled = true }
			}
		}
		let failed = route == .extras && failExtras
		if failed { failExtras = false }
		let response = try #require(
			HTTPURLResponse(url: url, statusCode: failed ? 503 : 200, httpVersion: nil, headerFields: nil))
		return (payload(route), response)
	}

	func release() {
		pending?.resume()
		pending = nil
	}

	func verify() {
		#expect(!rejected)
		#expect(Set(audit) == Set(Route.allCases.map { "GET " + $0.rawValue }))
	}

	private func payload(_ route: Route) -> Data {
		let movie = """
			{"id":7,"title":"\(fixture.title)","year":2025,"monitored":true,"hasFile":true,
			"isAvailable":true,"runtime":103,"overview":"Two friends follow a signal across the sea."}
			"""
		switch route {
		case .status: return Data(#"{"appName":"Radarr","version":"\#(fixture.version)"}"#.utf8)
		case .movies: return Data("[\(movie)]".utf8)
		case .movie: return Data(movie.utf8)
		case .files: return Data(#"[{"movieId":7,"size":123456789,"edition":"Festival"}]"#.utf8)
		case .extras: return Data(#"[{"movieId":7,"title":"Trailer"}]"#.utf8)
		case .credits: return Data(#"[{"personName":"\#(fixture.cast)","type":"cast"}]"#.utf8)
		case .poster, .fanart: return fixture.artwork(poster: route == .poster)
		}
	}
}
