import Foundation

public enum MonitorChange: Sendable {
	case series(Bool)
	case newSeasons(Bool)
	case season(Int, Bool)
	case episodes(Set<Int>, Bool)
	case preset(MonitorPreset)
}

extension Client {
	public func monitor(seriesID: Int, change: MonitorChange) async throws {
		guard seriesID > 0 else { throw Failure.invalidResponse }
		switch change {
		case .episodes(let ids, let value):
			guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
			let payload: [String: Any] = ["episodeIds": ids.sorted(), "monitored": value]
			_ = try await fetch("episode/monitor", method: "PUT", body: JSONSerialization.data(withJSONObject: payload))
		case .preset(let preset):
			var series: [String: Any] = ["id": seriesID]
			if preset != .monitorSpecials && preset != .unmonitorSpecials { series["monitored"] = preset != .none }
			let payload: [String: Any] = ["series": [series], "monitoringOptions": ["monitor": preset.rawValue]]
			_ = try await fetch("seasonpass", method: "POST", body: JSONSerialization.data(withJSONObject: payload))
		default:
			// Sonarr replaces editable fields on PUT. Preserve the fresh resource, including unknown fields.
			let path = "series/\(seriesID)"
			let bytes = try await fetch(path)
			let payload = try Self.updatedSeries(bytes, id: seriesID, change: change)
			_ = try await fetch(path, method: "PUT", body: payload)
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
