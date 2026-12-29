import Foundation

extension ProviderType {
	public var switches: [String] {
		switch self {
		case .indexer: ["enableRss", "enableAutomaticSearch", "enableInteractiveSearch"]
		case .downloadclient: ["enable", "removeCompletedDownloads", "removeFailedDownloads"]
		case .importlist: ["enableAutomaticAdd"]
		default: []
		}
	}
	public func supports(_ key: String, resource: Wire) -> Bool {
		if self == .indexer {
			if key == "enableRss" { return resource["supportsRss"].enabled }
			if key == "enableAutomaticSearch" || key == "enableInteractiveSearch" {
				return resource["supportsSearch"].enabled
			}
		}
		return resource[key] != .null
	}
	public func bulkPayload(_ items: [Provider], changes: [String: Wire], delete: Bool) throws -> Data {
		let ids = items.compactMap(\.serverID)
		guard !switches.isEmpty, !ids.isEmpty, Set(ids).count == items.count else { throw Failure.invalidResponse }
		var payload: [String: Wire] = ["ids": .list(ids.sorted().map(Wire.int))]
		if !delete {
			guard !changes.isEmpty else { throw Failure.invalidResponse }
			for (key, value) in changes {
				if self == .importlist && key == "rootFolderPath" {
					guard !value.string.isEmpty else { throw Failure.invalidResponse }
				} else if self == .importlist && key == "qualityProfileId" {
					guard (value.integer ?? 0) > 0 else { throw Failure.invalidResponse }
				} else if key == "priority" && self != .importlist {
					guard (1...50).contains(value.integer ?? 0) else { throw Failure.invalidResponse }
				} else {
					guard switches.contains(key), case .flag = value, items.allSatisfy({ supports(key, resource: $0.resource) })
					else {
						throw Failure.invalidResponse
					}
				}
				payload[key] = value
			}
		}
		return try JSONEncoder().encode(payload)
	}
}
extension Client {
	public func bulkProviders(
		_ type: ProviderType, items: [Provider], changes: [String: Wire], delete: Bool
	) async throws {
		let body = try type.bulkPayload(items, changes: changes, delete: delete)
		let current = try await providers(type)
		guard items.allSatisfy({ item in current.contains { $0.resource == item.resource } }) else {
			throw ConfigError.outdated
		}
		switch type {
		case .indexer:
			if delete {
				_ = try await bytes(.deleteIndexerBulk(), preserving: body)
			} else {
				_ = try await bytes(.putIndexerBulk(), preserving: body)
			}
		case .downloadclient:
			if delete {
				_ = try await bytes(.deleteDownloadClientBulk(), preserving: body)
			} else {
				_ = try await bytes(.putDownloadClientBulk(), preserving: body)
			}
		case .importlist:
			if delete {
				_ = try await bytes(.deleteImportListBulk(), preserving: body)
			} else {
				_ = try await bytes(.putImportListBulk(), preserving: body)
			}
		case .notification, .metadata: throw Failure.unsupported
		}
	}
}
