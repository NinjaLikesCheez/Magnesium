import Foundation

extension RadarrClient {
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
	public let quality: MovieSummary.QualityModel?
	public let size, sizeleft: Double?
	public let estimatedCompletionTime, timeleft: String?
	public let status, trackedDownloadStatus, trackedDownloadState: String?
	public let statusMessages: [Notice]?
	public let errorMessage: String?
}
