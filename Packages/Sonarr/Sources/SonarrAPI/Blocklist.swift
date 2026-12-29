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
		let source = filter.transport.flatMap(SonarrV3.DownloadProtocol.init(rawValue:))
		guard filter.transport == nil || source != nil else { throw Failure.invalidResponse }
		return try await decode(
			.getBlocklist(
				page: page, pageSize: 30, sortKey: filter.order.rawValue,
				sortDirection: filter.ascending ? .ascending : .descending,
				seriesIds: filter.series.map { [$0] }, protocols: source.map { [$0] }))
	}
	public func unblock(_ ids: Set<Int>) async throws {
		guard let first = ids.first, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
		if ids.count == 1 {
			_ = try await bytes(.deleteBlocklistById(id: first))
		} else {
			_ = try await bytes(.deleteBlocklistBulk(), body: .init(ids: ids.sorted().map(SonarrV3.integer)))
		}
	}
}
