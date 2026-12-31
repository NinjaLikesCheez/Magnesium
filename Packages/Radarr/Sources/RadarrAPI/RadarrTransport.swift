import Foundation

/// Trusted, single-hop transport. Never follow redirects or log requests, bodies or underlying errors.
public protocol RadarrTransport: Sendable {
	func send(_ request: URLRequest) async throws -> (Data, URLResponse)
	func send(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse)
}

extension RadarrTransport {
	public func send(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
		let result = try await send(request)
		guard result.0.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
		return result
	}
}

protocol RadarrSession: Sendable {
	func data(for request: URLRequest, delegate: (any URLSessionTaskDelegate)?) async throws -> (Data, URLResponse)
	func bytes(
		for request: URLRequest, delegate: (any URLSessionTaskDelegate)?
	) async throws -> (URLSession.AsyncBytes, URLResponse)
}

extension URLSession: RadarrSession {}

struct SessionTransport: RadarrTransport {
	private let session: any RadarrSession
	private static let sharedSession: URLSession = {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.urlCache = nil
		configuration.httpCookieStorage = nil
		configuration.urlCredentialStorage = nil
		return URLSession(configuration: configuration)
	}()

	init(session: any RadarrSession = SessionTransport.sharedSession) {
		self.session = session
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		try await session.data(for: request, delegate: RedirectBlocker())
	}

	func send(_ request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
		let (bytes, response) = try await session.bytes(for: request, delegate: RedirectBlocker())
		do {
			guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
			var data = Data()
			for try await byte in bytes {
				guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
				data.append(byte)
			}
			return (data, response)
		} catch {
			bytes.task.cancel()
			throw error
		}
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
