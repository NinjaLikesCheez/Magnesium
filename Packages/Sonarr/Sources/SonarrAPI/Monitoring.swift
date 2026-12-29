import Foundation

public enum MonitorChange: Sendable {
	case series(Bool)
	case newSeasons(Bool)
	case season(Int, Bool)
	case episodes(Set<Int>, Bool)
	case preset(MonitorPreset)
}

extension MonitorPreset {
	func seasonPass(_ ids: [Int32]) throws -> SonarrV3.SeasonPassResource {
		guard let monitor = SonarrV3.MonitorTypes(rawValue: rawValue) else { throw Failure.invalidResponse }
		// Specials-only edits must preserve each series' monitoring state.
		let monitored = self == .monitorSpecials || self == .unmonitorSpecials ? nil : self != .none
		return .init(
			series: ids.map { .init(id: $0, monitored: monitored) }, monitoringOptions: .init(monitor: monitor))
	}
}

extension Client {
	public func monitor(seriesID: Int, change: MonitorChange) async throws {
		guard seriesID > 0 else { throw Failure.invalidResponse }
		switch change {
		case .episodes(let ids, let value):
			guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
			_ = try await send(
				.putEpisodeMonitor(), body: .init(episodeIds: ids.sorted().map(SonarrV3.integer), monitored: value))
		case .preset(let preset):
			_ = try await send(.postSeasonPass(), body: preset.seasonPass([SonarrV3.integer(seriesID)]))
		default:
			// Sonarr replaces editable fields on PUT. Preserve the fresh resource, including unknown fields.
			let current = try await bytes(.getSeriesById(id: seriesID))
			let payload = try Self.updatedSeries(current, id: seriesID, change: change)
			_ = try await bytes(.putSeriesById(id: seriesID), preserving: payload)
		}
	}

	private static func updatedSeries(_ bytes: Data, id: Int, change: MonitorChange) throws -> Data {
		guard var fields = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], fields["id"] as? Int == id,
			var seasons = fields["seasons"] as? [[String: Any]]
		else { throw Failure.invalidResponse }
		switch change {
		case .series(let value): fields["monitored"] = value
		case .newSeasons(let value): fields["monitorNewItems"] = value ? "all" : "none"
		case .season(let number, let value):
			guard let index = seasons.firstIndex(where: { $0["seasonNumber"] as? Int == number }) else {
				throw Failure.invalidResponse
			}
			seasons[index]["monitored"] = value
			fields["seasons"] = seasons
		default: throw Failure.invalidResponse
		}
		fields["addOptions"] = nil
		return try JSONSerialization.data(withJSONObject: fields)
	}
}
