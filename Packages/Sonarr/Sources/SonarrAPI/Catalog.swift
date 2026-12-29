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
	public func writeCatalog(_ catalog: Catalog, original: Wire, value: Wire, delete: Bool = false) async throws {
		let path = catalog.rawValue
		let id = original["id"].integer
		let items: [Wire] = try await get(path)
		if let id {
			guard id > 0, items.contains(original) else { throw ConfigError.outdated }
			if delete {
				_ = try await fetch("\(path)/\(id)", method: "DELETE")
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
		let endpoint = path + (id.map { "/\($0)" } ?? "")
		_ = try await fetch(endpoint, method: id == nil ? "POST" : "PUT", body: JSONEncoder().encode(draft))
	}
}
