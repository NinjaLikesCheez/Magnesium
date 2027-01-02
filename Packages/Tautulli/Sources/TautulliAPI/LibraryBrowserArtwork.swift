import CoreGraphics
import Foundation
import ImageIO

private final class ArtworkRedirectPolicy: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

/// One memory-only cache per browser, never shared across installations.
package actor LibraryArtwork {
	private let connection: Connection
	private let session: URLSession
	private let cache: NSCache<NSString, CGImage>

	package init(connection: Connection) {
		self.connection = connection
		let config = URLSessionConfiguration.ephemeral
		config.urlCache = nil
		config.httpCookieStorage = nil
		config.urlCredentialStorage = nil
		config.httpMaximumConnectionsPerHost = 3
		config.timeoutIntervalForResource = 12
		session = URLSession(configuration: config)
		let cache = NSCache<NSString, CGImage>()
		cache.totalCostLimit = 4 * 1024 * 1024
		cache.countLimit = 48
		self.cache = cache
	}

	nonisolated func request(_ key: String) throws -> URLRequest {
		guard !key.isEmpty, key.utf8.allSatisfy({ (48...57).contains($0) }),
			let base = URL(string: connection.address),
			var url = URLComponents(url: base.appending(path: "api/v2"), resolvingAgainstBaseURL: false)
		else { throw TautulliError.invalidConnection }
		url.queryItems = [
			URLQueryItem(name: "cmd", value: "pms_image_proxy"), URLQueryItem(name: "rating_key", value: key),
			URLQueryItem(name: "width", value: "120"), URLQueryItem(name: "height", value: "180"),
			URLQueryItem(name: "img_format", value: "jpg"),
		]
		guard let endpoint = url.url else { throw TautulliError.invalidConnection }
		var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
		request.allHTTPHeaderFields = connection.headers
		request.setValue(connection.apiKey, forHTTPHeaderField: "X-Api-Key")
		return request
	}

	package func thumbnail(_ key: String) async throws -> CGImage? {
		try Task.checkCancellation()
		if let cached = cache.object(forKey: key as NSString) { return cached }
		let (bytes, response) = try await session.bytes(for: request(key), delegate: ArtworkRedirectPolicy())
		defer { bytes.task.cancel() }
		guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType?.hasPrefix("image/") == true,
			response.expectedContentLength <= 512_000
		else { return nil }
		var data = Data()
		for try await byte in bytes {
			if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
			guard data.count < 512_000 else { return nil }
			data.append(byte)
		}
		try Task.checkCancellation()
		let options =
			[
				kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 180,
				kCGImageSourceShouldCacheImmediately: true,
			] as CFDictionary
		guard let source = CGImageSourceCreateWithData(data as CFData, nil),
			let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
		else { return nil }
		try Task.checkCancellation()
		cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
		return image
	}
}
