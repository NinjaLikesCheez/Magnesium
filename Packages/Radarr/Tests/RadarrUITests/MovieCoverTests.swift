import Foundation
import ImageIO
import RadarrAPI
import Synchronization
import Testing

@testable import RadarrUI

final class CoverTransport: RadarrTransport {
	let paths = Mutex<[String]>([])
	let bytes: Data

	init(height: Int = 60) throws {
		let context = try #require(
			CGContext(
				data: nil, width: 40, height: height, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
		let output = NSMutableData()
		let destination = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
		CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
		try #require(CGImageDestinationFinalize(destination))
		bytes = output as Data
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(url.host == "example.invalid")
		#expect(url.query == nil)
		#expect(request.value(forHTTPHeaderField: "X-Api-Key") == "fixture")
		paths.withLock { $0.append(url.path) }
		return (bytes, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
	}

	func covers(_ installationID: UUID, _ generation: UUID) throws -> MovieCovers {
		let base = try #require(URL(string: "https://example.invalid/proxy"))
		let client = try RadarrClient(baseURL: base, apiKey: { "fixture" }, transport: self)
		return MovieCovers(installationID: installationID, generation: generation) { cover in
			try await client.cover(cover.movieID, kind: cover.kind)
		}
	}
}

struct MovieCoverTests {
	@Test func isolatesIdenticalIDsAcrossInstallationsAndEdits() async throws {
		let installation = UUID(), generation = UUID()
		let first = try CoverTransport().covers(installation, generation)
		let other = try CoverTransport(height: 70).covers(UUID(), generation)
		let edited = try CoverTransport(height: 80).covers(installation, UUID())
		let poster = MovieCover(movieID: 42, revision: "1")
		#expect(first.key(poster) != other.key(poster))
		#expect(first.key(poster) != edited.key(poster))
		#expect(try await first.image(poster)?.height == 60)
		#expect(other.cached(poster) == nil)
		#expect(edited.cached(poster) == nil)
		#expect(try await other.image(poster)?.height == 70)
		#expect(try await edited.image(poster)?.height == 80)
	}

	@Test func requestsOnlyTypedLocalRoutesAndSeparatesRevisions() async throws {
		let transport = try CoverTransport()
		let covers = try transport.covers(UUID(), UUID())
		let poster = MovieCover(movieID: 42, revision: "https://public.invalid/path?secret=fixture")
		await covers.preload([poster])
		let warm = try #require(covers.cached(poster))
		let displayed = try await covers.image(poster)
		#expect(warm === displayed)
		_ = try await covers.image(MovieCover(movieID: 42, revision: "2"))
		_ = try await covers.image(MovieCover(movieID: 42, kind: .fanart, revision: "2"))
		#expect(
			transport.paths.withLock { $0 } == [
				"/proxy/api/v3/mediacover/42/poster.jpg", "/proxy/api/v3/mediacover/42/poster.jpg",
				"/proxy/api/v3/mediacover/42/fanart.jpg",
			])
	}

	@Test func warmsOnlyAShortWindow() async throws {
		let transport = try CoverTransport()
		let covers = try transport.covers(UUID(), UUID())
		await covers.preload((1...5000).map { MovieCover(movieID: $0, revision: nil) })
		#expect(transport.paths.withLock { $0.count } == 6)
	}
}
