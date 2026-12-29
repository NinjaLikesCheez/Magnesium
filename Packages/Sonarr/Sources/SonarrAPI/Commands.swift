import Foundation

public struct SearchCommand: Codable, Hashable, Sendable {
	public let name: String
	public let seriesId, seasonNumber: Int?
	public let episodeIds: [Int]?
	public let monitored: Bool?
	private init(_ name: String, series: Int? = nil, season: Int? = nil, ids: [Int]? = nil, monitored: Bool? = nil) {
		self.name = name
		seriesId = series
		seasonNumber = season
		episodeIds = ids
		self.monitored = monitored
	}
	// Local marker only: command tracking must not persist source paths or file lists.
	public static func maintenance(_ item: Maintenance) -> Self { Self(item.rawValue) }
	public static func refresh(_ id: Int) -> Self { Self("RefreshSeries", series: id) }
	public static func scan(_ id: Int) -> Self { Self("RescanSeries", series: id) }
	public static let resetServerKey = Self("ResetApiKey")
	public static let clearEvents = Self("ClearLog")
	public static let deleteLogs = Self("DeleteLogFiles")
	public static let deleteUpdateLogs = Self("DeleteUpdateLogFiles")
	public static let backup = Self("Backup")
	static let installVersion = Self("ApplicationUpdate")
	public static let checkVersion = Self("ApplicationUpdateCheck")
	public static let resetSizes = Self("ResetQualityDefinitions")
	public static let checkHealth = Self("CheckHealth")
	public static let clearBlocklist = Self("ClearBlocklist")
	public static let importTracking = Self("ImportTracking")
	public static func episodes(_ ids: Set<Int>) -> Self { Self("EpisodeSearch", ids: ids.sorted()) }
	public static func series(_ id: Int, season: Int? = nil) -> Self {
		Self(season == nil ? "SeriesSearch" : "SeasonSearch", series: id, season: season)
	}
	public static func wanted(cutoff: Bool, monitored: Bool, series: Int? = nil) -> Self {
		Self(cutoff ? "CutoffUnmetEpisodeSearch" : "MissingEpisodeSearch", series: series, monitored: monitored)
	}
}

public struct SonarrJob: Decodable, Identifiable, Sendable {
	public let id: Int
	public let name, status: String
	public let message, queued, started, ended, result: String?
	public var pending: Bool { status == "queued" || status == "started" }
}

extension Client {
	public func submit(_ command: SearchCommand) async throws -> SonarrJob {
		guard command != .importTracking, command.episodeIds?.isEmpty != true else { throw Failure.invalidResponse }
		return try await submitCommand(JSONEncoder().encode(command))
	}

	// Sonarr dispatches on name and expects command-specific fields at the top level.
	func submitCommand(_ body: Data) async throws -> SonarrJob {
		let data = try await bytes(.postCommand(), preserving: body)
		return try JSONDecoder().decode(SonarrJob.self, from: data)
	}
	public func commands() async throws -> [SonarrJob] { try await decode(.getCommand()) }
	public func command(_ id: Int) async throws -> SonarrJob { try await decode(.getCommandById(id: id)) }
	public func cancelQueued(_ id: Int) async throws { _ = try await send(.deleteCommandById(id: id)) }
}
