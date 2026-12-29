import Foundation

public struct BlockedRelease: Identifiable, Decodable, Sendable {
	public let id, seriesId: Int
	public let episodeIds: [Int]?
	public let sourceTitle, date, indexer, message, `protocol`: String?
	public let quality: EpisodeFile.Quality?
	public let series: Series?
}

public struct BlockFilter: Equatable, Sendable {
	public enum Order: String, CaseIterable, Sendable {
		case date, indexer, title = "sourceTitle", series = "series.sortTitle"
	}
	public var order = Order.date
	public var ascending = false
	public var series: Int?
	public var transport: String?
	public init() {}
}

extension Client {
	public func blocked(_ filter: BlockFilter, page: Int) async throws -> Page<BlockedRelease> {
		var query: Query = [
			.init(name: "page", value: String(page)), .init(name: "pageSize", value: "30"),
			.init(name: "sortKey", value: filter.order.rawValue),
			.init(name: "sortDirection", value: filter.ascending ? "ascending" : "descending"),
		]
		if let id = filter.series { query.append(.init(name: "seriesIds", value: String(id))) }
		if let value = filter.transport { query.append(.init(name: "protocols", value: value)) }
		return try await get("blocklist", query: query)
	}
	public func unblock(_ ids: Set<Int>) async throws {
		guard let first = ids.first, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
		if ids.count == 1 {
			_ = try await fetch("blocklist/\(first)", method: "DELETE")
		} else {
			let data = try JSONEncoder().encode(["ids": ids.sorted()])
			_ = try await fetch("blocklist/bulk", method: "DELETE", body: data)
		}
	}
}
