import ImageIO
import SonarrAPI
import SwiftUI
import Synchronization

/// One cache per connection. Share requests, but don't let an offscreen cell
/// cancel artwork still needed by another view.
actor Covers {
	enum Kind: String { case poster, fanart }
	private struct Pending {
		let task: Task<Data, Error>
		var readers: Set<UUID>
	}
	private var pending: [String: Pending] = [:]
	private let compressed = NSCache<NSString, NSData>()
	private let decoded = Mutex(NSCache<NSString, CGImage>())

	init() {
		compressed.countLimit = 200
		compressed.totalCostLimit = 32 * 1024 * 1024
		decoded.withLock {
			$0.countLimit = 40
			$0.totalCostLimit = 48 * 1024 * 1024
		}
	}

	private func release(_ reader: UUID, for key: String) {
		guard pending[key]?.readers.remove(reader) != nil, pending[key]?.readers.isEmpty == true else { return }
		pending.removeValue(forKey: key)?.task.cancel()
	}

	func data(_ id: Int, client: Client, kind: Kind = .poster) async throws -> Data {
		try Task.checkCancellation()
		let key = "\(kind.rawValue):\(id)"
		if let bytes = compressed.object(forKey: key as NSString) { return bytes as Data }
		let reader = UUID()
		let task: Task<Data, Error>
		if let existing = pending[key] {
			task = existing.task
			pending[key]?.readers.insert(reader)
		} else {
			task = Task {
				switch kind {
				case .poster: try await client.poster(id)
				case .fanart: try await client.fanart(id)
				}
			}
			pending[key] = Pending(task: task, readers: [reader])
		}
		defer { release(reader, for: key) }
		let bytes = try await withTaskCancellationHandler {
			try await task.value
		} onCancel: {
			Task { await self.release(reader, for: key) }
		}
		try Task.checkCancellation()
		compressed.setObject(bytes as NSData, forKey: key as NSString, cost: bytes.count)
		return bytes
	}

	/// Warm a short window, not the entire library. Visible cells join the same requests.
	func preload(_ ids: [Int], client: Client) async {
		for id in ids.prefix(6) {
			guard !Task.isCancelled else { return }
			_ = try? await image(id, client: client)
		}
	}

	nonisolated func cached(_ id: Int, kind: Kind = .poster) -> CGImage? {
		decoded.withLock { $0.object(forKey: "\(kind.rawValue):\(id)" as NSString) }
	}

	func image(_ id: Int, client: Client, kind: Kind = .poster) async throws -> CGImage? {
		let key = "\(kind.rawValue):\(id)" as NSString
		if let image = cached(id, kind: kind) { return image }
		let bytes = try await data(id, client: client, kind: kind)
		if let image = cached(id, kind: kind) { return image }
		guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else {
			compressed.removeObject(forKey: key)
			return nil
		}
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: kind == .poster ? 1080 : 1440,
		]
		guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
			compressed.removeObject(forKey: key)
			return nil
		}
		decoded.withLock {
			$0.setObject(image, forKey: "\(kind.rawValue):\(id)" as NSString, cost: image.bytesPerRow * image.height)
		}
		return image
	}
}

struct Poster: View {
	let id: Int
	let library: Library
	@State private var loaded: (id: Int, source: Covers, image: CGImage?)?
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.scenePhase) private var phase
	var body: some View {
		let current = loaded?.id == id && loaded?.source === library.covers
		Color.secondary.opacity(0.1).aspectRatio(2.0 / 3, contentMode: .fit).overlay {
			if let image = (current ? loaded?.image : nil) ?? library.covers.cached(id) {
				Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
			} else if current {
				Image(systemName: "tv").foregroundStyle(.secondary)
			}
		}.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
			.task(id: phase == .active ? id : nil) {
				guard phase == .active else { return }
				let covers = library.covers
				let warm = covers.cached(id)
				let result: CGImage?
				if let warm { result = warm } else { result = try? await covers.image(id, client: library.client) }
				guard !Task.isCancelled else { return }
				withAnimation(reduceMotion || warm != nil ? nil : .easeOut(duration: 0.16)) {
					loaded = (id, covers, result)
				}
			}
	}
}
