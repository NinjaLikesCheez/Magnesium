import ImageIO
import SwiftUI

actor PublicArtworkCache {
	typealias Fetch = @Sendable (URL) async throws -> (Data, URLResponse)
	static let shared: PublicArtworkCache = {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.urlCache = nil
		configuration.urlCredentialStorage = nil
		configuration.httpCookieStorage = nil
		configuration.httpShouldSetCookies = false
		let session = URLSession(configuration: configuration)
		return PublicArtworkCache { url in
			let (bytes, response) = try await session.bytes(from: url, delegate: PublicArtworkRedirects())
			let limit = 8 * 1024 * 1024
			do {
				guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
				guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
				return (try await read(bytes, limit: limit), response)
			} catch {
				bytes.task.cancel()
				throw error
			}
		}
	}()

	static func read<S: AsyncSequence>(_ bytes: S, limit: Int) async throws -> Data where S.Element == UInt8 {
		var data = Data()
		for try await byte in bytes {
			guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
			data.append(byte)
		}
		return data
	}

	static func accepts(_ url: URL) -> Bool {
		url.scheme == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
			&& url.query == nil && url.fragment == nil
	}

	private let fetch: Fetch
	private let decoded = NSCache<NSString, CGImage>()
	private let sources = NSCache<NSURL, NSData>()
	private struct Pending {
		let task: Task<Data?, Never>
		var readers: Set<UUID>
	}
	private var pending: [URL: Pending] = [:]

	init(fetch: @escaping Fetch) {
		self.fetch = fetch
		sources.countLimit = 64
		sources.totalCostLimit = 16 * 1024 * 1024
		decoded.countLimit = 80
		decoded.totalCostLimit = 32 * 1024 * 1024
	}

	private func release(_ reader: UUID, for url: URL) {
		guard pending[url]?.readers.remove(reader) != nil, pending[url]?.readers.isEmpty == true else { return }
		pending.removeValue(forKey: url)?.task.cancel()
	}

	private func bytes(for url: URL) async -> Data? {
		if let data = sources.object(forKey: url as NSURL) { return data as Data }
		let reader = UUID()
		let task: Task<Data?, Never>
		if let existing = pending[url] {
			task = existing.task
			pending[url]?.readers.insert(reader)
		} else {
			task = Task { [fetch] in
				guard !Task.isCancelled, let (data, response) = try? await fetch(url),
					(response as? HTTPURLResponse)?.statusCode == 200
				else { return nil }
				return data
			}
			pending[url] = Pending(task: task, readers: [reader])
		}
		defer { release(reader, for: url) }
		return await withTaskCancellationHandler {
			await task.value
		} onCancel: {
			Task { await self.release(reader, for: url) }
		}
	}

	func image(_ url: URL, maxPixels: Int) async -> CGImage? {
		guard Self.accepts(url), !Task.isCancelled else { return nil }
		let key = "\(maxPixels):\(url.absoluteString)" as NSString
		if let image = decoded.object(forKey: key) { return image }
		guard let data = await bytes(for: url), !Task.isCancelled else { return nil }
		if let image = decoded.object(forKey: key) { return image }
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceShouldCacheImmediately: true,
			kCGImageSourceThumbnailMaxPixelSize: maxPixels,
		]
		guard let source = CGImageSourceCreateWithData(data as CFData, nil),
			let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
		else { return nil }
		sources.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
		decoded.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
		return image
	}
}

private final class PublicArtworkRedirects: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest
	) async -> URLRequest? {
		guard let url = request.url, PublicArtworkCache.accepts(url) else { return nil }
		return URLRequest(url: url)
	}
}

struct PublicArtwork<Content: View, Placeholder: View>: View {
	let url: URL?
	let maxPixels: Int
	@ViewBuilder let content: (Image) -> Content
	@ViewBuilder let placeholder: () -> Placeholder
	@State private var loaded: (request: Request, image: CGImage)?

	private struct Request: Equatable {
		let url: URL?
		let maxPixels: Int
	}

	var body: some View {
		let request = Request(url: url, maxPixels: maxPixels)
		Group {
			if let loaded, loaded.request == request {
				content(Image(decorative: loaded.image, scale: 1))
			} else {
				placeholder()
			}
		}
		.task(id: request) {
			guard let url else { loaded = nil; return }
			let image = await PublicArtworkCache.shared.image(url, maxPixels: maxPixels)
			guard !Task.isCancelled else { return }
			loaded = image.map { (request, $0) }
		}
	}
}
