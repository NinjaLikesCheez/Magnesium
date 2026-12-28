import ImageIO
import SonarrAPI
import SwiftUI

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
	private let decoded = NSCache<NSString, CGImage>()

	init() {
		compressed.countLimit = 200
		compressed.totalCostLimit = 32 * 1024 * 1024
		decoded.countLimit = 40
		decoded.totalCostLimit = 48 * 1024 * 1024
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

	func image(_ id: Int, client: Client, kind: Kind = .poster) async throws -> CGImage? {
		let key = "\(kind.rawValue):\(id)" as NSString
		if let image = decoded.object(forKey: key) { return image }
		let bytes = try await data(id, client: client, kind: kind)
		if let image = decoded.object(forKey: key) { return image }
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
		decoded.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
		return image
	}
}

struct Poster: View {
	let id: Int
	let library: Library
	@State private var image: CGImage?
	@Environment(\.scenePhase) private var phase
	var body: some View {
		Color.secondary.opacity(0.1).aspectRatio(2.0 / 3, contentMode: .fit).overlay {
			if let image {
				Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
			} else {
				Image(systemName: "tv")
			}
		}.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
			.task(id: phase == .active ? id : nil) {
				guard phase == .active else { return }
				let result = try? await library.covers.image(id, client: library.client)
				if !Task.isCancelled { image = result }
			}
	}
}
