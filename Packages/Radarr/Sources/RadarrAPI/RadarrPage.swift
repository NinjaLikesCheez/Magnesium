import Foundation

public struct RadarrPage<Record: Decodable & Sendable>: Decodable, Sendable {
	public let page, pageSize, totalRecords: Int
	public let records: [Record]

	private enum CodingKeys: CodingKey { case page, pageSize, totalRecords, records }

	public init(from decoder: any Decoder) throws {
		let fields = try decoder.container(keyedBy: CodingKeys.self)
		page = try fields.decode(Int.self, forKey: .page)
		pageSize = try fields.decode(Int.self, forKey: .pageSize)
		totalRecords = try fields.decode(Int.self, forKey: .totalRecords)
		records = try fields.decode([Record]?.self, forKey: .records) ?? []
	}
}

extension RadarrClient {
	public func page<Record>(
		_ path: String, page: Int, pageSize: Int, query: [URLQueryItem] = []
	) async throws -> RadarrPage<Record> {
		let valid = 1...Int(Int32.max)
		guard valid.contains(page), valid.contains(pageSize),
			!query.contains(where: { ["page", "pagesize"].contains($0.name.lowercased()) })
		else { throw RadarrError.invalidURL }
		return try await get(
			path,
			query: query + [
				URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "pageSize", value: String(pageSize)),
			])
	}
}
