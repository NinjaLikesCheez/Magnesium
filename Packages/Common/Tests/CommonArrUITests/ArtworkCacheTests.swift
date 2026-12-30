import Foundation
import ImageIO
import Synchronization
import Testing

@testable import CommonArrUI

struct ArtworkCacheTests {
	@Test func invalidatingWhilePreloadingStopsTheRemainingWindow() async {
		let cache = ArtworkCache()
		let seen = Mutex<[Int]>([])
		await cache.preload(Array(1...20)) { item in
			seen.withLock { $0.append(item) }
			await cache.removeAll()
		}
		#expect(seen.withLock { $0 } == [1])
	}

	@Test func cancellingOneReaderLeavesTheOtherDownloadRunning() async throws {
		let cache = ArtworkCache()
		let (gate, finish) = AsyncStream<Void>.makeStream()
		let calls = Mutex(0)
		let fetch: ArtworkCache.Fetch = {
			calls.withLock { $0 += 1 }
			for await _ in gate {}
			try Task.checkCancellation()
			return Data([42])
		}
		let first = Task { try await cache.data("poster", fetch: fetch) }
		let second = Task { try await cache.data("poster", fetch: fetch) }
		defer { finish.finish() }
		let deadline = ContinuousClock.now.advanced(by: .seconds(3))
		while await cache.readerCount(for: "poster") < 2, ContinuousClock.now < deadline { await Task.yield() }
		try #require(await cache.readerCount(for: "poster") == 2)
		first.cancel()
		await #expect(throws: CancellationError.self) { try await first.value }
		finish.finish()
		#expect(try await second.value == Data([42]))
		#expect(calls.withLock { $0 } == 1)
	}

	@Test func lastReaderCancelsBeforeUncooperativeFetchReturns() async throws {
		let cache = ArtworkCache()
		let (started, signal) = AsyncStream<Void>.makeStream()
		let (gate, release) = AsyncStream<Void>.makeStream()
		// Waiting on an independent task ignores cancellation of the fetch.
		let blocked = Task { for await _ in gate {} }
		defer { release.finish() }
		let returned = Mutex(false)
		let reader = Task {
			defer { returned.withLock { $0 = true } }
			return try await cache.data("cover") {
				signal.finish()
				await blocked.value
				return Data([1])
			}
		}
		for await _ in started {}
		reader.cancel()
		let deadline = ContinuousClock.now.advanced(by: .seconds(3))
		while !returned.withLock({ $0 }), ContinuousClock.now < deadline { await Task.yield() }
		try #require(returned.withLock { $0 })
		await #expect(throws: CancellationError.self) { try await reader.value }
		#expect(try await cache.data("cover") { Data([2]) } == Data([2]))
	}

	@Test func invalidationRejectsLateBytesAndAllowsReplacement() async throws {
		let cache = ArtworkCache()
		let (started, signal) = AsyncStream<Void>.makeStream()
		let (gate, finish) = AsyncStream<Void>.makeStream()
		let stale = Task {
			try await cache.data("cover") {
				signal.finish()
				for await _ in gate {}
				return Data([1])
			}
		}
		for await _ in started {}
		await cache.removeAll()
		finish.finish()
		await #expect(throws: CancellationError.self) { try await stale.value }
		let replacement = try await cache.data("cover") { Data([2]) }
		#expect(replacement == Data([2]))
	}

	@Test func brokenBytesAreRetriedAndPressureDropsBothLayers() async throws {
		let cache = ArtworkCache()
		let calls = Mutex(0)
		let jpeg = try artworkFixture()
		let fetch: ArtworkCache.Fetch = {
			let call = calls.withLock {
				$0 += 1; return $0
			}
			return call == 1 ? Data([0]) : jpeg
		}
		#expect(try await cache.image("art", maxPixels: 40, fetch: fetch) == nil)
		let next = try await cache.image("art", maxPixels: 40, fetch: fetch)
		#expect(next?.height == 40)
		#expect(cache.cached("art", maxPixels: 40) === next)
		await cache.removeAll()
		#expect(cache.cached("art", maxPixels: 40) == nil)
		_ = try await cache.image("art", maxPixels: 40, fetch: fetch)
		#expect(calls.withLock { $0 } == 3)
	}
}

func artworkFixture() throws -> Data {
	let context = try #require(
		CGContext(
			data: nil, width: 800, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
			space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
	let bytes = NSMutableData()
	let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
	CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
	try #require(CGImageDestinationFinalize(destination))
	return bytes as Data
}
