import ImageIO
import SonarrAPI
import SwiftUI

actor Covers {
	private let cache = NSCache<NSNumber, NSData>()
	init() {
		cache.countLimit = 120
		cache.totalCostLimit = 12 * 1024 * 1024
	}
	func data(_ id: Int, client: Client) async throws -> Data {
		let key = NSNumber(value: id)
		if let data = cache.object(forKey: key) { return data as Data }
		let data = try await client.poster(id)
		try Task.checkCancellation()
		cache.setObject(data as NSData, forKey: key, cost: data.count)
		return data
	}
	func image(_ id: Int, client: Client) async throws -> CGImage? {
		let bytes = try await data(id, client: client)
		guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 450,
		]
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
	}
}

struct Poster: View {
	let id: Int
	let library: Library
	@State private var image: CGImage?
	@Environment(\.scenePhase) private var phase
	var body: some View {
		Color.secondary.opacity(0.1).aspectRatio(2.0 / 3, contentMode: .fit).overlay {
			if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else { Image(systemName: "tv") }
		}.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
			.task(id: phase == .active ? id : nil) {
				guard phase == .active else { return }
				let result = try? await library.covers.image(id, client: library.client)
				if !Task.isCancelled { image = result }
			}
	}
}
