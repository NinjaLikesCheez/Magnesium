import Foundation

/// Accept only the reviewed, single JSON document. Never follow a server-supplied link or filename.
struct ReportDownload {
	static let limit = 5 * 1024 * 1024
	let size: Int
	let fields: Set<String>
	private var data = Data()

	init(size: Int, fields: Set<String>) throws {
		guard size > 0 else { throw ReportFailure.invalid }
		guard size <= Self.limit else { throw ReportFailure.tooLarge }
		self.size = size
		self.fields = fields
		data.reserveCapacity(size)
	}

	mutating func append(_ byte: UInt8) throws {
		guard data.count < size else { throw ReportFailure.tooLarge }
		data.append(byte)
	}

	func finish() throws -> Data {
		guard data.count == size,
			let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
			rows.allSatisfy({ row in
				!row.isEmpty && fields.isSuperset(of: row.keys)
					&& row.values.allSatisfy { $0 is String || $0 is NSNumber || $0 is NSNull }
			})
		else { throw ReportFailure.invalid }
		return try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .withoutEscapingSlashes])
	}
}

private final class ReportRedirectPolicy: NSObject, URLSessionTaskDelegate {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(nil)
	}
}

extension TautulliClient {
	@MainActor
	package func downloadReport(_ job: ReportJob, authorized: @MainActor () -> Bool) async throws -> Data {
		guard case .ready(let size) = try await reportStatus(job, authorized: authorized)
		else { throw ReportFailure.invalid }
		let download = try ReportDownload(size: size, fields: job.selection.fields)
		guard let base = URL(string: connection.address),
			var parts = URLComponents(url: base.appending(path: "api/v2"), resolvingAgainstBaseURL: false)
		else { throw TautulliError.invalidConnection }
		parts.queryItems = [
			URLQueryItem(name: "cmd", value: "download_export"), URLQueryItem(name: "export_id", value: String(job.id)),
		]
		guard let url = parts.url else { throw TautulliError.invalidConnection }
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
		request.allHTTPHeaderFields = connection.headers
		request.setValue(connection.apiKey, forHTTPHeaderField: "X-Api-Key")
		request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
		let config = URLSessionConfiguration.ephemeral
		config.urlCache = nil
		config.httpCookieStorage = nil
		config.urlCredentialStorage = nil
		config.timeoutIntervalForResource = 60
		let session = URLSession(configuration: config)
		defer { session.invalidateAndCancel() }
		guard !Task.isCancelled, authorized() else { throw CancellationError() }
		let (bytes, response) = try await session.bytes(for: request, delegate: ReportRedirectPolicy())
		guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
			http.expectedContentLength < 0 || http.expectedContentLength == Int64(size)
		else { throw ReportFailure.invalid }
		guard !Task.isCancelled, authorized() else { throw CancellationError() }
		let result = try await download.consume(bytes)
		guard !Task.isCancelled, authorized() else { throw CancellationError() }
		return result
	}
}

extension ReportDownload {
	@concurrent fileprivate func consume(_ bytes: URLSession.AsyncBytes) async throws -> Data {
		var download = self
		for try await byte in bytes {
			try Task.checkCancellation()
			try download.append(byte)
		}
		try Task.checkCancellation()
		return try download.finish()
	}
}
