import Foundation
import ImageIO
import Synchronization

/// One instance per authenticated connection, or a separate one for anonymous images.
/// The caller owns the source identity and transport. Pixel sizes share only the original bytes.
public actor ArtworkCache {
	public typealias Fetch = @Sendable () async throws -> Data
	private typealias Reader = CheckedContinuation<Data, any Error>
	private struct Pending {
		let token: UUID
		let task: Task<Void, Never>
		var readers: [UUID: Reader]
	}

	private var pending: [String: Pending] = [:]
	private let compressed = NSCache<NSString, NSData>()
	private let decoded = Mutex(NSCache<NSString, CGImage>())
	private var epoch = UUID()
	nonisolated let identity = UUID()

	public init(anonymous: Bool = false) {
		compressed.countLimit = anonymous ? 64 : 200
		compressed.totalCostLimit = (anonymous ? 16 : 32) * 1024 * 1024
		decoded.withLock {
			$0.countLimit = anonymous ? 80 : 40
			$0.totalCostLimit = (anonymous ? 32 : 48) * 1024 * 1024
		}
	}

	/// NSCache also evicts under pressure. Explicit invalidation fences off late completions.
	public func removeAll() {
		epoch = UUID()
		compressed.removeAllObjects()
		decoded.withLock { $0.removeAllObjects() }
		for request in pending.values {
			request.task.cancel()
			for reader in request.readers.values { reader.resume(throwing: CancellationError()) }
		}
		pending.removeAll()
	}

	func readerCount(for key: String) -> Int { pending[key]?.readers.count ?? 0 }

	private func cancel(_ id: UUID, for key: String) {
		guard let reader = pending[key]?.readers.removeValue(forKey: id) else { return }
		if pending[key]?.readers.isEmpty == true, let request = pending.removeValue(forKey: key) {
			request.task.cancel()
		}
		reader.resume(throwing: CancellationError())
	}

	private func start(_ key: String, fetch: @escaping Fetch, id: UUID, reader: Reader) {
		if pending[key] != nil {
			pending[key]?.readers[id] = reader
			return
		}
		let token = UUID()
		let task = Task {
			let result: Result<Data, any Error>
			do {
				try Task.checkCancellation()
				result = .success(try await fetch())
			} catch {
				result = .failure(error)
			}
			guard pending[key]?.token == token, let request = pending.removeValue(forKey: key) else { return }
			if case .success(let bytes) = result {
				compressed.setObject(bytes as NSData, forKey: key as NSString, cost: bytes.count)
			}
			for subscriber in request.readers.values { subscriber.resume(with: result) }
		}
		pending[key] = Pending(token: token, task: task, readers: [id: reader])
	}

	public func data(_ key: String, fetch: @escaping Fetch) async throws -> Data {
		try Task.checkCancellation()
		if let bytes = compressed.object(forKey: key as NSString) { return bytes as Data }
		let id = UUID()
		let bytes: Data = try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { reader in
				start(key, fetch: fetch, id: id, reader: reader)
			}
		} onCancel: {
			Task { await self.cancel(id, for: key) }
		}
		try Task.checkCancellation()
		return bytes
	}

	/// Warm a short window sequentially. Visible cells join the same requests.
	public func preload<Item: Sendable>(
		_ items: [Item], load: @Sendable (Item) async -> Void
	) async {
		let originalEpoch = epoch
		for item in items.prefix(6) {
			guard originalEpoch == epoch, !Task.isCancelled else { return }
			await load(item)
		}
	}

	public nonisolated func cached(_ key: String, maxPixels: Int) -> CGImage? {
		decoded.withLock { $0.object(forKey: "\(maxPixels):\(key)" as NSString) }
	}

	public func image(_ key: String, maxPixels: Int, fetch: @escaping Fetch) async throws -> CGImage? {
		try Task.checkCancellation()
		guard (1...1440).contains(maxPixels) else { return nil }
		if let image = cached(key, maxPixels: maxPixels) { return image }
		let originalEpoch = epoch
		let bytes = try await data(key, fetch: fetch)
		guard originalEpoch == epoch else { throw CancellationError() }
		if let image = cached(key, maxPixels: maxPixels) { return image }
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: maxPixels,
		]
		guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
			let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
		else {
			compressed.removeObject(forKey: key as NSString)
			return nil
		}
		try Task.checkCancellation()
		decoded.withLock {
			$0.setObject(image, forKey: "\(maxPixels):\(key)" as NSString, cost: image.bytesPerRow * image.height)
		}
		return image
	}
}
