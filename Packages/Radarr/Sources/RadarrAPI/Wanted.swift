import Foundation

public enum WantedSource: String, Sendable {
	case missing, cutoff
}

extension RadarrClient {
	/// Both controllers filter by exact monitoring state and default to Radarr's sort title.
	public func wanted(
		_ source: WantedSource, monitored: Bool, page number: Int, pageSize: Int
	) async throws -> RadarrPage<MovieSummary> {
		let result: RadarrPage<MovieSummary> = try await page(
			"wanted/\(source.rawValue)", page: number, pageSize: pageSize,
			query: [URLQueryItem(name: "monitored", value: String(monitored))])
		guard (1...number).contains(result.page), result.pageSize == pageSize,
			result.totalRecords >= 0, result.records.count <= pageSize
		else { throw RadarrError.invalidResponse }
		try validateMovieIDs(result.records)
		return result
	}

	public func wantedProfiles() async throws -> [WantedProfile] {
		try await get("qualityprofile")
	}
}

public struct WantedProfile: Decodable, Sendable {
	public struct Item: Decodable, Sendable {
		public struct Quality: Decodable, Sendable {
			public let id: Int
			public let name: String?
		}
		public let id: Int?
		public let name: String?
		public let quality: Quality?
		public let allowed: Bool?
		public let items: [Item]?
	}

	public let id: Int
	public let upgradeAllowed: Bool?
	public let cutoff: Int?
	public let items: [Item]?

	/// MovieCutoffService uses the first allowed quality when upgrades are disabled.
	/// A member of a group has the same cutoff rank as the group itself.
	public var target: String? {
		let item: Item?
		if upgradeAllowed == false {
			item = items?.first { $0.allowed == true }
		} else if let cutoff, cutoff > 0 {
			item = items?.first { entry in
				entry.quality?.id == cutoff || entry.id == cutoff
					|| entry.items?.contains { $0.quality?.id == cutoff } == true
			}
		} else {
			return nil
		}
		guard let name = item?.quality?.name ?? item?.name, !name.isEmpty else { return nil }
		return name
	}
}
