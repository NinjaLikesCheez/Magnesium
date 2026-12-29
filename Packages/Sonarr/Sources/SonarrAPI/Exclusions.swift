import Foundation

public struct Exclusion: Codable, Identifiable, Sendable, Equatable {
	public let id: Int?
	public var tvdbId: Int
	public var title: String
	public init(id: Int? = nil, tvdbId: Int, title: String) { self.id = id; self.tvdbId = tvdbId; self.title = title }
}
extension Client {
	public func exclusions(_ page: Int) async throws -> Page<Exclusion> {
		try await get(
			"importlistexclusion/paged",
			query: [
				.init(name: "page", value: String(page)), .init(name: "pageSize", value: "30"),
				.init(name: "sortKey", value: "id"), .init(name: "sortDirection", value: "descending"),
			])
	}
	public func saveExclusion(_ item: Exclusion) async throws {
		guard item.tvdbId > 0, !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			throw Failure.invalidResponse
		}
		let path = "importlistexclusion" + (item.id.map { "/\($0)" } ?? "")
		_ = try await fetch(path, method: item.id == nil ? "POST" : "PUT", body: JSONEncoder().encode(item))
	}
	public func deleteExclusions(_ ids: Set<Int>) async throws {
		guard let first = ids.first, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
		if ids.count == 1 {
			_ = try await fetch("importlistexclusion/\(first)", method: "DELETE")
		} else {
			let body = try JSONEncoder().encode(["ids": ids.sorted()])
			_ = try await fetch("importlistexclusion/bulk", method: "DELETE", body: body)
		}
	}
}
