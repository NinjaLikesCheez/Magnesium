import Foundation
import ImageIO
import SonarrAPI
import Synchronization
import Testing

@testable import SonarrUI

@Test func originalArtworkIsSharedAndDecodedOncePerConnection() async throws {
	let context = try #require(
		CGContext(
			data: nil, width: 800, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
			space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
	let bytes = NSMutableData()
	let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
	CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
	try #require(CGImageDestinationFinalize(destination))
	let jpeg = bytes as Data
	let calls = Mutex<[String]>([])
	let client = try Client(
		address: "https://example.invalid/tv", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			calls.withLock { $0.append(url.path) }
			await Task.yield()
			return (jpeg, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
		})
	let cache = Covers()
	async let first = cache.image(42, client: client)
	async let second = cache.image(42, client: client)
	let (left, right) = try await (first, second)
	let again = try await cache.image(42, client: client)
	#expect(cache.cached(42) === again)
	#expect(left?.height == 1080)
	#expect(left === right)
	#expect(left === again)
	_ = try await cache.image(42, client: client, kind: .fanart)
	#expect(calls.withLock { $0 } == ["/tv/api/v3/mediacover/42/poster.jpg", "/tv/api/v3/mediacover/42/fanart.jpg"])

	await cache.preload([43], client: client)
	let warm = try #require(cache.cached(43))
	let displayed = try await cache.image(43, client: client)
	#expect(warm === displayed)
	#expect(calls.withLock { $0.count } == 3)
}

@Test func cancelledCoverDoesNotPoisonNextRequest() async throws {
	let (started, signal) = AsyncStream<Void>.makeStream()
	let calls = Mutex(0)
	let client = try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			let count = calls.withLock {
				$0 += 1; return $0
			}
			if count == 1 {
				signal.finish()
				try await Task.sleep(for: .seconds(5))
			}
			return (
				Data([UInt8(count)]),
				try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	let cache = Covers()
	let first = Task { try await cache.data(8, client: client) }
	for await _ in started {}
	first.cancel()
	await #expect(throws: CancellationError.self) { try await first.value }
	let next = try await cache.data(8, client: client)
	#expect(next == Data([2]))
}

@Test func lookupHeaderAcceptsOnlyPublicHTTPSArtworkWithoutCredentials() throws {
	func artwork(_ url: String) throws -> URL? {
		let json = #"{"tvdbId":1,"title":"Sky","images":[{"coverType":"fanart","remoteUrl":"\#(url)"}]}"#
		return try JSONDecoder().decode(LookupHit.Record.self, from: Data(json.utf8)).fanart
	}
	#expect(try artwork("https://example.invalid/art.jpg")?.lastPathComponent == "art.jpg")
	#expect(try artwork("http://example.invalid/art.jpg") == nil)
	#expect(try artwork("https://example.invalid/art.jpg?key=private") == nil)
	#expect(try artwork("https://user@example.invalid/art.jpg") == nil)
}
