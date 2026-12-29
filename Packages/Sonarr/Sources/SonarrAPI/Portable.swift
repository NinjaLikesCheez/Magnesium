import Foundation

extension Catalog {
	public static func portable(_ draft: Wire) throws -> String {
		var output: Wire = .map([
			"name": draft["name"], "includeCustomFormatWhenRenaming": .flag(draft["includeCustomFormatWhenRenaming"].enabled),
		])
		output["specifications"] = .list(
			draft["specifications"].items.map { item in
				var fields: Wire = .map([:])
				for field in item["fields"].items { fields[field["name"].string] = field["value"] }
				return .map([
					"implementation": item["implementation"], "name": item["name"], "required": .flag(item["required"].enabled),
					"negate": .flag(item["negate"].enabled), "fields": fields,
				])
			})
		let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		return String(data: try encoder.encode(output), encoding: .utf8) ?? ""
	}
	public static func decodeFormat(_ text: String, schema: [Wire]) throws -> Wire {
		let raw = try JSONDecoder().decode(Wire.self, from: Data(text.utf8))
		guard !raw["name"].string.isEmpty, !raw["specifications"].items.isEmpty else { throw ConfigError.outdated }
		var names = Set<String>()
		var result: Wire = .map([
			"name": raw["name"], "includeCustomFormatWhenRenaming": .flag(raw["includeCustomFormatWhenRenaming"].enabled),
		])
		var specs: [Wire] = []
		for item in raw["specifications"].items {
			guard let template = schema.first(where: { $0["implementation"] == item["implementation"] }),
				case .map(let fields) = item["fields"], !item["name"].string.isEmpty,
				names.insert(item["name"].string.lowercased()).inserted
			else { throw ConfigError.outdated }
			var provider = Provider(template)
			for (key, value) in fields {
				guard provider.fields.contains(where: { $0["name"].string == key }) else { throw ConfigError.outdated }
				provider.set(key, value)
			}
			provider.resource["name"] = item["name"]
			for key in ["negate", "required"] { provider.resource[key] = .flag(item[key].enabled) }
			specs.append(provider.resource)
		}
		result["specifications"] = .list(specs)
		return result
	}
}
