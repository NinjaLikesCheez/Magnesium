import Foundation

extension RadarrClient {
	/// QueueController resolves tracked entries by download ID, not just queue ID.
	package func queueSnapshot(size: Int = 50) async throws -> [QueueItem] {
		var page = try await queue(page: 1, pageSize: size)
		if page.totalRecords > size, page.totalRecords <= 10_000 {
			page = try await queue(page: 1, pageSize: page.totalRecords)
		}
		let downloads = page.records.compactMap(\.downloadId).filter { !$0.isEmpty }
		guard page.records.count == page.totalRecords, Set(downloads).count == downloads.count,
			Set(page.records.map(\.id)).count == page.records.count else { throw RadarrError.invalidResponse }
		return page.records
	}

	/// QueueController combines transfers and pending releases. Its GET by ID isn't implemented.
	public func queue(page number: Int, pageSize: Int) async throws -> RadarrPage<QueueItem> {
		let result: RadarrPage<QueueItem> = try await page(
			"queue", page: number, pageSize: pageSize,
			query: [
				URLQueryItem(name: "includeUnknownMovieItems", value: "true"),
				URLQueryItem(name: "includeMovie", value: "true"),
			])
		// The controller can rewind when the queue shrinks between requests.
		guard (1...number).contains(result.page), result.pageSize == pageSize, result.records.count <= pageSize else {
			throw RadarrError.invalidResponse
		}
		return result
	}
}

public struct QueueItem: Identifiable, Decodable, Sendable {
	public struct Notice: Decodable, Sendable {
		public let title: String?
		public let messages: [String]?
	}

	public let id: Int
	public let movieId: Int?
	public let movie: MovieSummary?
	public let title, downloadClient, indexer: String?
	public let downloadId, added, outputPath: String?
	public let downloadClientHasPostImportCategory: Bool?
	public let quality: MovieSummary.QualityModel?
	public let size, sizeleft: Double?
	public let estimatedCompletionTime, timeleft: String?
	public let status, trackedDownloadStatus, trackedDownloadState: String?
	public let statusMessages: [Notice]?
	public let errorMessage: String?
}

public enum QueueAction: Equatable, Sendable {
	public struct Removal: Equatable, Sendable {
		public enum Client: Sendable { case keep, category, delete }
		public enum Block: Sendable { case none, block, replace }
		public var client: Client
		public var block: Block

		public init(client: Client = .keep, block: Block = .none) {
			self.client = client
			self.block = block
		}
	}

	case grab
	case remove(Removal)

	var flags: [URLQueryItem] {
		guard case .remove(let options) = self else { return [] }
		return [
			URLQueryItem(name: "removeFromClient", value: String(options.client == .delete)),
			URLQueryItem(name: "blocklist", value: String(options.block != .none)),
			URLQueryItem(name: "skipRedownload", value: String(options.block != .replace)),
			URLQueryItem(name: "changeCategory", value: String(options.client == .category)),
		]
	}
}
