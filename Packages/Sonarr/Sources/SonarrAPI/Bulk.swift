import Foundation

public struct BatchEdit: Sendable {
	public var fields: [String: String] = [:]
	public var tags: Set<Int> = []
	public var move = false
	public init() {}
	public func payload(_ ids: Set<Int>) throws -> Wire {
		guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { throw ConfigError.outdated }
		if let preset = fields["preset"], MonitorPreset(rawValue: preset) != nil {
			return .map([
				"series": .list(ids.sorted().map { .map(["id": .int($0), "monitored": .flag(preset != "none")]) }),
				"monitoringOptions": .map(["monitor": .text(preset)]),
			])
		}
		var changes: [String: Wire] = [:]
		for (key, value) in fields where !value.isEmpty {
			switch key {
			case "monitored", "seasonFolder": changes[key] = .flag(value == "true")
			case "seriesType", "monitorNewItems": changes[key] = .text(value)
			case "qualityProfileId": if let id = Int(value) { changes[key] = .int(id) }
			case "rootFolderPath": changes[key] = .text(value); changes["moveFiles"] = .flag(move)
			case "applyTags":
				guard ["add", "remove", "replace"].contains(value), !tags.isEmpty || value == "replace" else {
					throw ConfigError.outdated
				}
				changes[key] = .text(value); changes["tags"] = .list(tags.sorted().map(Wire.int))
			default: break
			}
		}
		guard !changes.isEmpty else { throw ConfigError.outdated }
		changes["seriesIds"] = .list(ids.sorted().map(Wire.int))
		return .map(changes)
	}
}
extension Client {
	public func updateBatch(_ shows: [Series], draft: BatchEdit) async throws {
		let payload = try draft.payload(Set(shows.map(\.id)))
		try await checkSelection(shows)
		let pass = !payload["series"].items.isEmpty
		_ = try await fetch(
			pass ? "seasonpass" : "series/editor", method: pass ? "POST" : "PUT", body: JSONEncoder().encode(payload))
	}
	func checkSelection(_ shows: [Series]) async throws {
		let current = try await series()
		let valid = shows.allSatisfy { show in
			current.contains { $0.id == show.id && $0.tvdbId == show.tvdbId && $0.path == show.path }
		}
		guard valid && !shows.isEmpty else { throw ConfigError.outdated }
	}
}
