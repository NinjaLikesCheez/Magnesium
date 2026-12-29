import Foundation

public struct Exclusion: Codable, Identifiable, Sendable, Equatable {
	public let id: Int?
	public var tvdbId: Int
	public var title: String
	public init(id: Int? = nil, tvdbId: Int, title: String) { self.id = id; self.tvdbId = tvdbId; self.title = title }
}
extension Client {
	public func exclusions(_ page: Int) async throws -> Page<Exclusion> {
		try await decode(.getImportListExclusionPaged(page: page, pageSize: 30, sortKey: "id", sortDirection: .descending))
	}
	public func saveExclusion(_ item: Exclusion) async throws {
		guard item.tvdbId > 0, !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			throw Failure.invalidResponse
		}
		let body = try SonarrV3.ImportListExclusionResource(
			id: item.id.map(SonarrV3.integer), tvdbId: SonarrV3.integer(item.tvdbId), title: item.title)
		if let id = item.id {
			_ = try await bytes(.putImportListExclusionById(id: id), body: body)
		} else {
			_ = try await bytes(.postImportListExclusion(), body: body)
		}
	}
	public func deleteExclusions(_ ids: Set<Int>) async throws {
		guard let first = ids.first, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
		if ids.count == 1 {
			_ = try await bytes(.deleteImportListExclusionById(id: first))
		} else {
			_ = try await bytes(.deleteImportListExclusionBulk(), body: .init(ids: Set(ids.map(SonarrV3.integer))))
		}
	}
}
