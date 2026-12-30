import Foundation
import ImageIO
import Synchronization
import Testing

@testable import SonarrUI

struct PublicArtworkTests {
	@Test func rejectsPrivateURLsBeforeFetching() async throws {
		let cache = PublicArtworkCache { _ in
			Issue.record("Unexpected network request")
			throw URLError(.badURL)
		}
		let url = try #require(URL(string: "https://example.invalid/art?token=synthetic"))
		#expect(await cache.image(url, maxPixels: 400) == nil)
	}

	@Test func sharesDownsampledImages() async throws {
		let url = try #require(URL(string: "https://example.invalid/poster"))
		let context = try #require(
			CGContext(
				data: nil, width: 800, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
		let bytes = NSMutableData()
		let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
		CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
		try #require(CGImageDestinationFinalize(destination))
		let jpeg = bytes as Data
		let calls = Mutex(0)
		let cache = PublicArtworkCache { request in
			calls.withLock { $0 += 1 }
			await Task.yield()
			return (jpeg, try #require(HTTPURLResponse(url: request, statusCode: 200, httpVersion: nil, headerFields: nil)))
		}
		async let first = cache.image(url, maxPixels: 400)
		async let second = cache.image(url, maxPixels: 400)
		let (left, right) = await (first, second)
		let again = await cache.image(url, maxPixels: 400)
		#expect(left?.height == 400)
		#expect(left === right)
		#expect(left === again)
		#expect(calls.withLock { $0 } == 1)
		let detail = await cache.image(url, maxPixels: 640)
		#expect(detail?.height == 640)
		#expect(calls.withLock { $0 } == 1)
	}

	@Test func lastReaderCancelsDownload() async throws {
		let url = try #require(URL(string: "https://example.invalid/art"))
		let (started, signal) = AsyncStream<Void>.makeStream()
		let cancelled = Mutex(false)
		let cache = PublicArtworkCache { _ in
			signal.finish()
			defer { cancelled.withLock { $0 = Task.isCancelled } }
			try await Task.sleep(for: .seconds(2))
			throw URLError(.timedOut)
		}
		let reader = Task { await cache.image(url, maxPixels: 400) }
		for await _ in started {}
		reader.cancel()
		_ = await reader.value
		#expect(cancelled.withLock { $0 })
	}

	@Test func oversizedStreamStopsEarly() async throws {
		let stream = AsyncStream<UInt8> { continuation in
			for byte in UInt8(0)...4 { continuation.yield(byte) }
			continuation.finish()
		}
		await #expect(throws: URLError.self) {
			try await PublicArtworkCache.read(stream, limit: 3)
		}
	}
}
