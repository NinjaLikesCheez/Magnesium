import Foundation

public enum Catalog: String, Sendable {
	case tags = "tag", rules = "autotagging", formats = "customformat", profiles = "qualityprofile"
	public var title: String {
		switch self {
		case .tags: "Tags"
		case .rules: "Automatic Tagging"
		case .formats: "Custom Formats"
		case .profiles: "Quality Profiles"
		}
	}
	public var nameKey: String { self == .tags ? "label" : "name" }
	public static func label(_ input: String) throws -> String {
		let value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		guard !value.isEmpty else { throw ConfigError.outdated }
		return value
	}
	public static func usage(_ detail: Wire) -> [String] {
		guard case .map(let fields) = detail else { return [] }
		return fields.keys.sorted().filter { $0.hasSuffix("Ids") && !detail[$0].items.isEmpty }.map { key in
			String(key.dropLast(3)) + ": " + detail[key].items.map(\.string).joined(separator: ", ")
		}
	}
}
extension Client {
	public func catalogItems(_ kind: Catalog) async throws -> [Wire] {
		switch kind {
		case .tags: try await decode(.getTag())
		case .rules: try await decode(.getAutoTagging())
		case .formats: try await decode(.getCustomFormat())
		case .profiles: try await decode(.getQualityProfile())
		}
	}

	public func catalogSchema(_ kind: Catalog) async throws -> [Wire] {
		switch kind {
		case .rules: try await decode(.getAutoTaggingSchema())
		case .formats: try await decode(.getCustomFormatSchema())
		case .tags, .profiles: throw Failure.unsupported
		}
	}

	public func qualityTemplate() async throws -> Wire { try await decode(.getQualityProfileSchema()) }
	public func seriesUsage() async throws -> [Wire] { try await decode(.getSeries()) }
	public func tagUsage() async throws -> [Wire] { try await decode(.getTagDetail()) }

	public enum FormatChange: Sendable {
		case delete
		case includeWhenRenaming(Bool)
	}

	public func changeFormats(_ ids: Set<Int>, change: FormatChange) async throws {
		guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { throw Failure.invalidResponse }
		let selection = try Set(ids.map(SonarrV3.integer))
		switch change {
		case .delete:
			_ = try await send(.deleteCustomFormatBulk(), body: .init(ids: selection))
		case .includeWhenRenaming(let include):
			_ = try await bytes(.putCustomFormatBulk(), body: .init(ids: selection, includeCustomFormatWhenRenaming: include))
		}
	}

	public func writeCatalog(_ catalog: Catalog, original: Wire, value: Wire, delete: Bool = false) async throws {
		let id = original["id"].integer
		let items = try await catalogItems(catalog)
		if let id {
			guard id > 0, items.contains(original) else { throw ConfigError.outdated }
			if delete {
				switch catalog {
				case .tags: _ = try await send(.deleteTagById(id: id))
				case .rules: _ = try await send(.deleteAutoTaggingById(id: id))
				case .formats: _ = try await send(.deleteCustomFormatById(id: id))
				case .profiles: _ = try await send(.deleteQualityProfileById(id: id))
				}
				return
			}
		}
		guard !delete else { throw ConfigError.outdated }
		var draft = value
		if catalog == .tags {
			let name = try Catalog.label(value["label"].string)
			let duplicate = items.contains { $0["id"].integer != id && $0["label"].string.lowercased() == name }
			guard !duplicate else { throw ConfigError.outdated }
			draft["label"] = .text(name)
		}
		let data = try JSONEncoder().encode(draft)
		switch catalog {
		case .tags: try await saveResource(data, id: id, create: .postTag(), update: { .putTagById(id: $0) })
		case .rules:
			try await saveResource(data, id: id, create: .postAutoTagging(), update: { .putAutoTaggingById(id: $0) })
		case .formats:
			try await saveResource(data, id: id, create: .postCustomFormat(), update: { .putCustomFormatById(id: $0) })
		case .profiles:
			try await saveResource(data, id: id, create: .postQualityProfile(), update: { .putQualityProfileById(id: $0) })
		}
	}
}
