import Foundation

public struct BatchEdit: Sendable {
	public var fields: [String: String] = [:]
	public var tags: Set<Int> = []
	public var move = false
	public init() {}
	public enum Payload: Sendable {
		case seasonPass(SonarrV3.SeasonPassResource)
		case editor(SonarrV3.SeriesEditorResource)
	}

	public func payload(_ ids: Set<Int>) throws -> Payload {
		guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { throw ConfigError.outdated }
		let selection = try ids.sorted().map(SonarrV3.integer)
		if let preset = fields["preset"], !preset.isEmpty {
			guard let option = MonitorPreset(rawValue: preset) else { throw ConfigError.outdated }
			return try .seasonPass(option.seasonPass(selection))
		}
		var changes = SonarrV3.SeriesEditorResource(seriesIds: selection)
		let edits = fields.filter { !$0.value.isEmpty }
		guard !edits.isEmpty else { throw ConfigError.outdated }
		for (key, value) in edits {
			switch key {
			case "monitored", "seasonFolder":
				guard let flag = Bool(value) else { throw ConfigError.outdated }
				if key == "monitored" { changes.monitored = flag } else { changes.seasonFolder = flag }
			case "seriesType":
				guard let type = SonarrV3.SeriesTypes(rawValue: value) else { throw ConfigError.outdated }
				changes.seriesType = type
			case "monitorNewItems":
				guard let option = SonarrV3.NewItemMonitorTypes(rawValue: value) else { throw ConfigError.outdated }
				changes.monitorNewItems = option
			case "qualityProfileId":
				guard let id = Int32(value), id > 0 else { throw ConfigError.outdated }
				changes.qualityProfileId = id
			case "rootFolderPath": changes.rootFolderPath = value; changes.moveFiles = move
			case "applyTags":
				guard let mode = SonarrV3.ApplyTags(rawValue: value), !tags.isEmpty || mode == .replace else {
					throw ConfigError.outdated
				}
				changes.applyTags = mode
				changes.tags = try tags.sorted().map(SonarrV3.integer)
			default: throw ConfigError.outdated
			}
		}
		return .editor(changes)
	}
}
extension Client {
	public func updateBatch(_ shows: [Series], draft: BatchEdit) async throws {
		let payload = try draft.payload(Set(shows.map(\.id)))
		try await checkSelection(shows)
		switch payload {
		case .seasonPass(let body): _ = try await send(.postSeasonPass(), body: body)
		case .editor(let body): _ = try await send(.putSeriesEditor(), body: body)
		}
	}
	func checkSelection(_ shows: [Series]) async throws {
		let current = try await series()
		let valid = shows.allSatisfy { show in
			current.contains { $0.id == show.id && $0.tvdbId == show.tvdbId && $0.path == show.path }
		}
		guard valid && !shows.isEmpty else { throw ConfigError.outdated }
	}
}
