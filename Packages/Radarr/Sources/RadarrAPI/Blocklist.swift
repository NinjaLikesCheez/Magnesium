import Foundation

public struct BlockedRelease: Identifiable, Decodable, Equatable, Sendable {
	public struct Movie: Decodable, Equatable, Sendable {
		public let id: Int?
		public let title: String?
	}

	public let id: Int
	public let movieId: Int?
	public let movie: Movie?
	public let sourceTitle, date, indexer, message, `protocol`: String?
}

extension RadarrClient {
	public func removeBlocklistEntry(_ id: Int) async throws {
		guard id > 0, Int32(exactly: id) != nil else { throw RadarrError.validation }
		try await delete("blocklist/\(id)", expectedStatus: 200)
	}

	/// Never authorize a clear or infer absence from a partial window.
	public func blocklist(movieID: Int? = nil, pageSize: Int = 50) async throws -> [BlockedRelease] {
		var rows: [BlockedRelease] = []
		if let movieID {
			guard movieID > 0, Int32(exactly: movieID) != nil else { throw RadarrError.validation }
			rows = try await get("blocklist/movie", query: [.init(name: "movieId", value: String(movieID))])
			guard rows.allSatisfy({ $0.movieId == movieID }) else { throw RadarrError.invalidResponse }
		} else {
			var number = 1
			var total: Int?
			repeat {
				let result: RadarrPage<BlockedRelease> = try await page(
					"blocklist", page: number, pageSize: pageSize,
					query: [.init(name: "sortKey", value: "date"), .init(name: "sortDirection", value: "descending")])
				guard result.page == number, result.pageSize == pageSize,
					(0...Int(Int32.max)).contains(result.totalRecords), total == nil || result.totalRecords == total,
					result.records.count == min(pageSize, result.totalRecords - rows.count)
				else { throw RadarrError.invalidResponse }
				total = result.totalRecords
				rows.append(contentsOf: result.records)
				if rows.count == result.totalRecords { break }
				number += 1
			} while true
		}
		var ids = Set<Int>()
		guard rows.allSatisfy({ $0.id > 0 && Int32(exactly: $0.id) != nil && ids.insert($0.id).inserted }) else {
			throw RadarrError.invalidResponse
		}
		return rows
	}
}
