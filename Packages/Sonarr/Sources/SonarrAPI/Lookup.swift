import Foundation

public struct LookupHit: Identifiable, Sendable {
	public var id: Int { record.tvdbId }
	public let record: Record
	let source: Data
	public struct Record: Decodable, Sendable {
		public let tvdbId: Int
		public let title: String
		public let folder, network, overview, status, seriesType, remotePoster: String?
		public let year: Int?
		public let originalLanguage: Named?
		public let seasons: [Season]?
		public var poster: URL? {
			guard let remotePoster, let url = URL(string: remotePoster), url.scheme == "https",
				url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
			else { return nil }
			return url
		}
	}
	public func installed(in shows: [Series]) -> Series? { shows.first { $0.tvdbId == id } }
}

extension Client {
	public func lookup(_ term: String) async throws -> [LookupHit] {
		let raw = try await fetch("series/lookup", query: [URLQueryItem(name: "term", value: term)])
		guard let rows = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] else {
			throw Failure.invalidResponse
		}
		var seen = Set<Int>()
		return try rows.compactMap { row in
			try Task.checkCancellation()
			let data = try JSONSerialization.data(withJSONObject: row)
			guard let record = try? JSONDecoder().decode(LookupHit.Record.self, from: data) else {
				throw Failure.invalidResponse
			}
			guard record.tvdbId > 0, seen.insert(record.tvdbId).inserted else { return nil }
			return LookupHit(record: record, source: data)
		}
	}
}
