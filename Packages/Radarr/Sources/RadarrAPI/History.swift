import Foundation

extension RadarrClient {
	/// Use the paged controller for both scopes. /history/movie returns an unbounded array.
	public func history(
		page number: Int, pageSize: Int, movieID: Int? = nil, downloadID: String? = nil
	) async throws -> RadarrPage<HistoryEvent> {
		var query = [
			URLQueryItem(name: "includeMovie", value: "true"),
			URLQueryItem(name: "sortKey", value: "date"),
			URLQueryItem(name: "sortDirection", value: "descending"),
		]
		if let movieID {
			guard movieID > 0, Int32(exactly: movieID) != nil else { throw RadarrError.validation }
			query.append(URLQueryItem(name: "movieIds", value: String(movieID)))
		}
		if let downloadID {
			query.append(URLQueryItem(name: "downloadId", value: downloadID))
		}
		let result: RadarrPage<HistoryEvent> = try await page("history", page: number, pageSize: pageSize, query: query)
		guard (1...number).contains(result.page), result.pageSize == pageSize, result.totalRecords >= 0,
			result.records.count <= pageSize, result.records.allSatisfy({ event in
				event.id > 0 && Int32(exactly: event.id) != nil && (movieID == nil || movieID == event.movieId)
			})
		else { throw RadarrError.invalidResponse }
		return result
	}
}

public struct HistoryEvent: Decodable, Identifiable, Sendable {
	/// Don't retain the opaque data dictionary: it can include authenticated download URLs.
	public struct Details: Decodable, Sendable {
		public let reason: String?
		public let releaseID: ReleaseResult.ID?
		private enum CodingKeys: String, CodingKey {
			case reason, original = "Reason", guid, originalGuid = "Guid", indexerId, originalIndexer = "IndexerId"
		}

		public init(from decoder: any Decoder) throws {
			let fields = try decoder.container(keyedBy: CodingKeys.self)
			reason = try fields.decodeIfPresent(String.self, forKey: .reason)
				?? fields.decodeIfPresent(String.self, forKey: .original)
			func string(_ key: CodingKeys) -> String? { try? fields.decode(String.self, forKey: key) }
			releaseID = ReleaseResult.historyIdentity(
				indexer: string(.indexerId) ?? string(.originalIndexer), guid: string(.guid) ?? string(.originalGuid))
		}
	}

	public let id: Int
	public let movieId: Int?
	public let movie: MovieSummary?
	public let sourceTitle, eventType, date, downloadId: String?
	public let quality: MovieSummary.QualityModel?
	public let data: Details?
}
