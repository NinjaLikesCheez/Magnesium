import SwiftUI

/// Decorative thumbnail; the surrounding row supplies its accessible title.
public struct ArtworkPoster: View {
	private struct Request: Equatable {
		let source: UUID
		let key: String
	}
	private let cache: ArtworkCache
	private let key: String
	private let placeholder: String
	private let fetch: ArtworkCache.Fetch
	@State private var loaded: (request: Request, image: CGImage?)?
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.scenePhase) private var phase

	public init(cache: ArtworkCache, key: String, placeholder: String, fetch: @escaping ArtworkCache.Fetch) {
		self.cache = cache
		self.key = key
		self.placeholder = placeholder
		self.fetch = fetch
	}

	public var body: some View {
		let request = Request(source: cache.identity, key: key)
		let current = loaded?.request == request
		Color.secondary.opacity(0.1).aspectRatio(2.0 / 3, contentMode: .fit).overlay {
			if let image = (current ? loaded?.image : nil) ?? cache.cached(key, maxPixels: 1080) {
				Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
			} else if current {
				Image(systemName: placeholder).foregroundStyle(.secondary)
			}
		}.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
			.task(id: phase == .active ? request : nil) {
				guard phase == .active else { return }
				let warm = cache.cached(key, maxPixels: 1080)
				let result: CGImage?
				if let warm { result = warm } else { result = try? await cache.image(key, maxPixels: 1080, fetch: fetch) }
				guard !Task.isCancelled else { return }
				withAnimation(reduceMotion || warm != nil ? nil : .easeOut(duration: 0.16)) {
					loaded = (request, result)
				}
			}
	}
}
