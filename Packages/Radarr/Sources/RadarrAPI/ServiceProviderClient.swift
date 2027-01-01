import Foundation

extension RadarrClient {
	package func providerTags() async throws -> [MovieAddChoices.Tag] {
		let tags: [MovieAddChoices.Tag] = try await get("tag")
		guard Set(tags.map(\.id)).count == tags.count, tags.allSatisfy({ validID($0.id) }) else {
			throw RadarrError.invalidResponse
		}
		return tags.sorted { $0.id < $1.id }
	}

	package func saveProvider(_ item: ProviderResource, kind: ProviderKind) async throws -> Int {
		guard item.validSettings(for: kind), item["id"] == .null || item["id"] == .integer(0) || validID(item.id)
		else { throw RadarrError.validation }
		let saved: ProviderResource
		if item.id == 0 {
			guard !item.fields.contains(where: { $0["value"] == .text("********") }) else { throw RadarrError.validation }
			saved = try await post(kind.rawValue, body: item, expectedStatus: 201)
		} else {
			saved = try await put("\(kind.rawValue)/\(item.id)", body: item, expectedStatus: 202)
		}
		guard validID(saved.id), item.id == 0 || item.id == saved.id,
			saved.name == item.name, saved["implementation"] == item["implementation"],
			saved["configContract"] == item["configContract"] else { throw RadarrWriteError.uncertain }
		return saved.id
	}

	package func removeProvider(_ id: Int, kind: ProviderKind) async throws {
		guard validID(id) else { throw RadarrError.validation }
		try await delete("\(kind.rawValue)/\(id)", expectedStatus: 200)
	}

	package func updateProviders(_ bulk: ServiceProviderBulk, kind: ProviderKind, rows: [ProviderResource]) async throws {
		guard bulk.valid(for: kind, rows: rows) else { throw RadarrError.validation }
		// ProviderControllerBase: v6 Accepted, v7 Ok. Require the exact requested set and reconcile by GET.
		let saved: [ProviderResource] = try await put(kind.rawValue + "/bulk", body: bulk.payload)
		guard saved.count == bulk.ids.count, bulk.matchingIDs(in: saved) == bulk.ids else {
			throw RadarrWriteError.uncertain
		}
	}

	package func providerConfig(_ kind: ProviderKind) async throws -> ServiceProviderConfig {
		guard kind != .notification else { throw RadarrError.validation }
		let values: [String: FilterValue] = try await get("config/" + kind.rawValue)
		let config = ServiceProviderConfig(values: values)
		guard config.valid(for: kind) else { throw RadarrError.invalidResponse }
		return config
	}

	package func saveProviderConfig(_ config: ServiceProviderConfig, kind: ProviderKind) async throws {
		guard config.valid(for: kind) else { throw RadarrError.validation }
		let saved: [String: FilterValue] = try await put(
			"config/\(kind.rawValue)/1", body: config.values, expectedStatus: 202)
		guard saved == config.values else { throw RadarrWriteError.uncertain }
	}

	package func syncProviderRSS() async throws -> ServiceProviderSync {
		let command: ServiceProviderSync
		do {
			command = try await post("command", body: ["name": "RssSync"], expectedStatus: 201)
		} catch RadarrError.http(404) { throw RadarrWriteError.uncertain }
		guard validID(command.id), command.name == "RssSync" else { throw RadarrWriteError.uncertain }
		return command
	}

	package func providerSyncStatus(_ id: Int) async throws -> ServiceProviderSync {
		guard validID(id) else { throw RadarrError.validation }
		let command: ServiceProviderSync = try await get("command/\(id)")
		guard command.id == id, command.name == "RssSync" else { throw RadarrError.invalidResponse }
		return command
	}
}
