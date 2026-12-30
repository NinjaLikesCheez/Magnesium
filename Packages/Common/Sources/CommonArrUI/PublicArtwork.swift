import SwiftUI

/// Anonymous artwork uses a separate session, request policy and cache from every installation.
public struct PublicArtworkCache: Sendable {
	typealias Fetch = @Sendable (URL) async throws -> (Data, URLResponse)
	public static let shared: PublicArtworkCache = {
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

	public static func accepts(_ url: URL) -> Bool {
		url.baseURL == nil && url.scheme == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
			&& url.query == nil && url.fragment == nil
	}

	private let fetch: Fetch
	private let cache = ArtworkCache(anonymous: true)

	init(fetch: @escaping Fetch) { self.fetch = fetch }

	public func image(_ url: URL, maxPixels: Int) async -> CGImage? {
		guard Self.accepts(url) else { return nil }
		return try? await cache.image(url.absoluteString, maxPixels: maxPixels) { [fetch] in
			let (data, response) = try await fetch(url)
			guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
			return data
		}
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

public struct PublicArtwork<Content: View, Placeholder: View>: View {
	private let url: URL?
	private let maxPixels: Int
	private let content: (Image) -> Content
	private let placeholder: () -> Placeholder
	@State private var loaded: (request: Request, image: CGImage)?

	public init(
		url: URL?, maxPixels: Int, @ViewBuilder content: @escaping (Image) -> Content,
		@ViewBuilder placeholder: @escaping () -> Placeholder
	) {
		self.url = url
		self.maxPixels = maxPixels
		self.content = content
		self.placeholder = placeholder
	}

	private struct Request: Equatable {
		let url: URL?
		let maxPixels: Int
	}

	public var body: some View {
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
