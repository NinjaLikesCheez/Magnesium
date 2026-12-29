import Foundation

public struct SeriesEdit: Sendable {
	public let original: Wire
	public var fields: Wire
	public var move = false
	public init(_ resource: Wire) { original = resource; fields = resource }
	public static let editable = [
		"qualityProfileId", "seriesType", "tags", "monitored", "monitorNewItems", "seasonFolder", "path",
	]
	public var changed: [String] { Self.editable.filter { fields[$0] != original[$0] } }
	public var moving: Bool { move && changed.contains("path") }
	public func payload(_ latest: Wire) throws -> Data {
		guard latest["id"] == original["id"], latest["tvdbId"] == original["tvdbId"], !changed.isEmpty else {
			throw ConfigError.outdated
		}
		var merged = latest
		for key in changed {
			guard latest[key] == original[key] else { throw ConfigError.outdated }
			merged[key] = fields[key]
		}
		guard case .map(var object) = merged else { throw Failure.invalidResponse }
		object["addOptions"] = nil
		return try JSONEncoder().encode(object)
	}
	public func accepts(_ value: Wire) -> Bool {
		changed.allSatisfy { key in
			if key == "tags" {
				return Set(fields[key].items.compactMap(\.integer)) == Set(value[key].items.compactMap(\.integer))
			}
			return fields[key] == value[key]
		}
	}
}

public struct EditedSeries: Sendable {
	public let current: Series?
	public let verified: Bool
	public let command: Int?
}

extension Client {
	public func editResource(_ id: Int) async throws -> Wire { try await get("series/\(id)") }
	public func suggestedFolder(_ id: Int) async throws -> String {
		let result: Wire = try await get("series/\(id)/folder")
		return result["folder"].string
	}
	public func editSeries(_ draft: SeriesEdit) async throws -> EditedSeries {
		guard let id = draft.original["id"].integer, id > 0 else { throw Failure.invalidResponse }
		let before = draft.moving ? try await commands().map(\.id) : []
		let latest = try await editResource(id)
		let body = try draft.payload(latest)
		let query: Query = draft.moving ? [.init(name: "moveFiles", value: "true")] : []
		do {
			_ = try await fetch("series/\(id)", query: query, method: "PUT", body: body)
		} catch Failure.validation(let issues) { throw Failure.validation(issues) } catch { try Task.checkCancellation() }
		let actual = try? await editResource(id)
		var moveID: Int?
		if draft.moving, let jobs: [Wire] = try? await get("command") {
			moveID =
				jobs.first { job in
					job["name"].string == "MoveSeries" && job["body"]["seriesId"].integer == id
						&& job["body"]["destinationPath"] == draft.fields["path"] && !before.contains(job["id"].integer ?? -1)
				}?["id"].integer
		}
		let current = try? await details(id)
		return EditedSeries(current: current, verified: actual.map(draft.accepts) == true, command: moveID)
	}
}
