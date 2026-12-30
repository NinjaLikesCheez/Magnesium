import Foundation

/// Trusted, single-hop transport. Never follow redirects or log requests, bodies or underlying errors.
public protocol RadarrTransport: Sendable {
	func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

struct SessionTransport: RadarrTransport {
	private static let session: URLSession = {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.urlCache = nil
		configuration.httpCookieStorage = nil
		configuration.urlCredentialStorage = nil
		return URLSession(configuration: configuration)
	}()

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		try await Self.session.data(for: request, delegate: RedirectBlocker())
	}
}

// Even a same-origin redirect could escape the installation's reverse-proxy base.
final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}
