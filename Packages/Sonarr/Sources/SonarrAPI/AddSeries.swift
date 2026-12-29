import Foundation

public struct RootFolder: Decodable, Identifiable, Sendable {
	public let id: Int
	public let path: String
	public let accessible: Bool?
	public let freeSpace: Int64?
	public let unmappedFolders: [RemotePath]?
}

public enum MonitorPreset: String, Codable, CaseIterable, Sendable {
	case all, future, missing, existing, firstSeason, lastSeason, pilot, recent, none, monitorSpecials, unmonitorSpecials
}

public struct AddPreferences: Codable, Sendable {
	public var rootID: Int?
	public var profileID: Int?
	public var tags: Set<Int> = []
	public var monitor = MonitorPreset.all
	public var monitorNew = true
	public var seasonFolder = true
	public var missing = true
	public var upgrades = true
	public init() {}
}

public struct AddRequest: Sendable {
	public let hit: LookupHit
	public let options: AddPreferences
	public let type: String
	public let root: String
	public init(hit: LookupHit, options: AddPreferences, type: String, root: String) {
		self.hit = hit
		self.options = options
		self.type = type
		self.root = root
	}
	public var suggestedPath: String {
		guard let folder = hit.record.folder, !folder.isEmpty else { return root }
		if root.hasSuffix("/") || root.hasSuffix("\\") { return root + folder }
		return root + (root.contains("\\") ? "\\" : "/") + folder
	}
	func payload() throws -> Data {
		guard var fields = try JSONSerialization.jsonObject(with: hit.source) as? [String: Any],
			let profile = options.profileID, profile > 0, !root.isEmpty
		else { throw Failure.invalidResponse }
		fields["id"] = nil
		fields["path"] = nil
		fields["rootFolderPath"] = root
		fields["qualityProfileId"] = profile
		fields["seriesType"] = type
		fields["seasonFolder"] = options.seasonFolder
		fields["tags"] = options.tags.sorted()
		fields["monitored"] = options.monitor != .none
		fields["monitorNewItems"] = options.monitorNew ? "all" : "none"
		fields["addOptions"] =
			[
				"monitor": options.monitor.rawValue,
				"searchForMissingEpisodes": options.missing,
				"searchForCutoffUnmetEpisodes": options.upgrades,
			] as [String: Any]
		return try JSONSerialization.data(withJSONObject: fields)
	}
}

extension Client {
	public func roots() async throws -> [RootFolder] { try await get("rootfolder") }
	public func installed(tvdbID: Int) async throws -> Series? {
		let rows: [Series] = try await get("series", query: [URLQueryItem(name: "tvdbId", value: String(tvdbID))])
		return rows.first { $0.tvdbId == tvdbID }
	}
	public func add(_ request: AddRequest) async throws -> Series {
		// Always check before submitting, including after a prior ambiguous response.
		if let found = try await installed(tvdbID: request.hit.id) { return found }
		let payload = try request.payload()
		do {
			let bytes = try await fetch("series", method: "POST", body: payload)
			if let created = try? JSONDecoder().decode(Series.self, from: bytes) {
				if created.tvdbId == request.hit.id, created.id > 0 { return created }
			}
		} catch {
			try Task.checkCancellation()
			if let found = try? await installed(tvdbID: request.hit.id) { return found }
			throw error
		}
		guard let found = try await installed(tvdbID: request.hit.id) else { throw Failure.invalidResponse }
		return found
	}
}
