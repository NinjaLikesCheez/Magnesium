import Foundation

package enum ProviderKind: String, Sendable, CaseIterable {
	case indexer, downloadclient, notification
}

package struct ProviderResult: Decodable, Sendable {
	package let id: Int
	package let isValid: Bool
}

enum ProviderReply {
	case single, all

	func check(_ data: Data, response: HTTPURLResponse) throws {
		guard response.value(forHTTPHeaderField: "Content-Range") == nil,
			response.mimeType != "text/html", response.mimeType != "application/xhtml+xml" else {
			throw RadarrWriteError.uncertain
		}
		switch self {
		case .single:
			let success = data == Data("{}".utf8) || data == Data("\"{}\"".utf8)
			guard response.statusCode == 204 ? data.isEmpty : success else { throw RadarrWriteError.uncertain }
		case .all:
			guard let rows = try? JSONDecoder().decode([ProviderResult].self, from: data),
				rows.allSatisfy(\.isValid) == (response.statusCode == 200) else { throw RadarrWriteError.uncertain }
		}
	}
}

// The same open JSON values as CustomFilterResource. Preserve unrecognized settings in place.
extension FilterValue {
	package subscript(key: String) -> Self {
		guard case .object(let map) = self else { return .null }
		return map[key] ?? .null
	}

	package var string: String {
		switch self {
		case .text(let value): value
		case .integer(let value): String(value)
		case .number(let value): NSDecimalNumber(decimal: value).stringValue
		default: ""
		}
	}

	package var items: [Self] { if case .list(let rows) = self { return rows }; return [] }
}

package struct ProviderResource: Codable, Equatable, Sendable, CustomStringConvertible {
	private var resource: [String: FilterValue]
	package var description: String { "ProviderResource(redacted)" }
	package var id: Int {
		if case .integer(let value) = resource["id"] { return value }
		return 0
	}
	package var name: String { resource["name"]?.string ?? "" }
	package var fields: [FilterValue] { resource["fields"]?.items ?? [] }
	package subscript(key: String) -> FilterValue {
		get { resource[key] ?? .null }
		set { resource[key] = newValue }
	}

	package var supportsCategories: Bool {
		let implementation = self["implementation"].string
		return ["Newznab", "Torznab"].contains(implementation)
			&& resource["configContract"] == .text(implementation + "Settings")
			&& fields.contains {
				$0["name"] == .text("categories") && $0["type"] == .text("select")
					&& $0["selectOptionsProviderAction"] == .text("newznabCategories")
			}
	}

	package init(from decoder: Decoder) throws {
		resource = try [String: FilterValue](from: decoder)
		guard case .list(let rows) = resource["fields"],
			resource["implementation"]?.string.isEmpty == false, resource["configContract"]?.string.isEmpty == false
		else { throw RadarrError.invalidResponse }
		let names = rows.map { $0["name"].string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
		guard !names.contains(""), Set(names).count == names.count else { throw RadarrError.invalidResponse }
	}

	package func encode(to encoder: Encoder) throws { try resource.encode(to: encoder) }

	package mutating func set(_ name: String, _ value: FilterValue) {
		var rows = fields
		guard let index = rows.firstIndex(where: { $0["name"] == .text(name) }),
			case .object(var field) = rows[index] else { return }
		field["value"] = value
		rows[index] = .object(field)
		resource["fields"] = .list(rows)
	}
}

extension RadarrClient {
	package func providers(_ kind: ProviderKind, templates: Bool = false) async throws -> [ProviderResource] {
		let rows: [ProviderResource] = try await get(kind.rawValue + (templates ? "/schema" : ""))
		guard templates || (rows.allSatisfy { validID($0.id) } && Set(rows.map(\.id)).count == rows.count) else {
			throw RadarrError.invalidResponse
		}
		return rows
	}

	package func providerCategories(_ resource: ProviderResource, kind: ProviderKind) async throws -> [FilterValue] {
		guard kind == .indexer, resource.supportsCategories else { throw RadarrError.validation }
		struct Reply: Decodable { let options: [FilterValue] }
		let reply: Reply = try await post("indexer/action/newznabCategories", body: resource, expectedStatus: 200)
		guard reply.options.allSatisfy({ option in
			guard case .integer(let id) = option["value"], id >= 0, Int32(exactly: id) != nil else { return false }
			return !option["name"].string.isEmpty
		}), Set(reply.options.map { $0["value"].string }).count == reply.options.count else {
			throw RadarrWriteError.uncertain
		}
		return reply.options
	}
}
