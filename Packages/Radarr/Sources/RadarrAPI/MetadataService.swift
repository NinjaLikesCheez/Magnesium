import Foundation

package struct ListServiceSync: Decodable, Sendable {
	package let id: Int
	private let name: String
	private let status: RadarrCommand.Status
	private let result: String?
	private struct Body: Decodable { let definitionId: Int? }
	private let body: Body?
	var valid: Bool { validID(id) && name == "ImportListSync" && body?.definitionId == nil }
	package var state: RadarrCommand.Status { status == .completed && result == "unsuccessful" ? .failed : status }
	package var active: Bool { state == .started || state == .queued }
}

extension RadarrClient {
	package func serviceSettings(_ kind: ListService) async throws -> [String: FilterValue] {
		let values: [String: FilterValue] = try await get("config/" + kind.rawValue)
		guard values["id"] == .integer(1), case .text(let setting) = values[kind.setting],
			kind.options.contains(setting) else { throw RadarrError.invalidResponse }
		return values
	}

	package func saveServiceSettings(
		_ kind: ListService, original: [String: FilterValue], setting: String
	) async throws {
		guard kind.options.contains(setting), original[kind.setting] != .text(setting),
			try await serviceSettings(kind) == original else { throw RadarrError.validation }
		var draft = original
		draft[kind.setting] = .text(setting)
		let reply: [String: FilterValue] = try await put("config/\(kind.rawValue)/1", body: draft, expectedStatus: 202)
		guard reply == draft, let saved = try? await serviceSettings(kind), saved == draft else {
			throw RadarrWriteError.uncertain
		}
	}

	package func syncLists(original: [String: FilterValue], lists: [ProviderResource]) async throws -> ListServiceSync {
		let current = try await services(.importlist)
		guard lists.contains(where: { $0["enabled"] == .flag(true) }), lists.count == current.count,
			try zip(lists, current).allSatisfy({ try $0.0.sameService(as: $0.1) }),
			try await serviceSettings(.importlist) == original else { throw RadarrError.validation }
		let job: ListServiceSync
		do {
			job = try await post("command", body: ["name": "ImportListSync"], expectedStatus: 201)
		} catch RadarrError.http(404) { throw RadarrWriteError.uncertain }
		guard job.valid else { throw RadarrWriteError.uncertain }
		return job
	}

	package func listSyncStatus(_ id: Int) async throws -> ListServiceSync {
		guard validID(id) else { throw RadarrError.validation }
		let job: ListServiceSync = try await get("command/\(id)")
		guard job.valid, job.id == id else { throw RadarrError.invalidResponse }
		return job
	}

	package func editLists(_ rows: [ProviderResource], changes: [String: FilterValue]) async throws -> Set<Int> {
		let ids = Set(rows.map(\.id))
		guard !ids.isEmpty, ids.count == rows.count, !changes.isEmpty,
			changes.allSatisfy({ key, value in
				if key == "minimumAvailability" { return MovieAvailability(rawValue: value.string) != nil }
				guard case .flag = value else { return false }
				return key == "enabled" || key == "enableAuto"
			}) else { throw RadarrError.validation }
		let current = try await services(.importlist)
		for row in rows {
			guard let existing = current.first(where: { $0.id == row.id }), try row.sameService(as: existing) else {
				throw RadarrError.validation
			}
		}
		var payload = changes
		payload["ids"] = .list(ids.sorted().map(FilterValue.integer))
		// v6 returns 202, v7 returns 200. Neither an echo nor a partial reply establishes persistence.
		do {
			let _: [ProviderResource] = try await put("importlist/bulk", body: payload)
		} catch is RadarrWriteError { /* Reconcile without repeating the edit. */ }
		guard let saved = try? await services(.importlist) else { throw RadarrWriteError.uncertain }
		return Set(saved.filter { row in
			ids.contains(row.id) && changes.allSatisfy { row[$0.key] == $0.value }
		}.map(\.id))
	}
}
