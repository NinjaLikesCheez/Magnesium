import Foundation
import ImageIO
import Synchronization
import Testing

@testable import CommonArrUI

struct PublicArtworkTests {
	@Test func anonymousArtworkRejectsRelativeAndCredentialBearingURLs() throws {
		let base = try #require(URL(string: "https://example.invalid/"))
		let relative = try #require(URL(string: "poster.jpg", relativeTo: base))
		#expect(!PublicArtworkCache.accepts(relative))
		for address in ["http://example.invalid", "https://user@example.invalid", "https://example.invalid/#fragment"] {
			let url = try #require(URL(string: address))
			#expect(!PublicArtworkCache.accepts(url))
		}
	}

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
		let jpeg = try artworkFixture()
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
			try await withTaskCancellationHandler {
				signal.finish()
				try await Task.sleep(for: .seconds(2))
			} onCancel: {
				cancelled.withLock { $0 = true }
			}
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
