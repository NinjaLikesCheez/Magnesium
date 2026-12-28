import Foundation

public enum Wire: Codable, Sendable, Equatable {
	case null, flag(Bool), number(Decimal), text(String), list([Wire]), map([String: Wire])
	public init(from decoder: Decoder) throws {
		let box = try decoder.singleValueContainer()
		if box.decodeNil() {
			self = .null
		} else if let value = try? box.decode(Bool.self) {
			self = .flag(value)
		} else if let value = try? box.decode(Decimal.self) {
			self = .number(value)
		} else if let value = try? box.decode(String.self) {
			self = .text(value)
		} else if let value = try? box.decode([Wire].self) {
			self = .list(value)
		} else {
			self = .map(try box.decode([String: Wire].self))
		}
	}
	public func encode(to encoder: Encoder) throws {
		var box = encoder.singleValueContainer()
		switch self {
		case .null: try box.encodeNil()
		case .flag(let value): try box.encode(value)
		case .number(let value): try box.encode(value)
		case .text(let value): try box.encode(value)
		case .list(let value): try box.encode(value)
		case .map(let value): try box.encode(value)
		}
	}
	public subscript(_ name: String) -> Wire {
		get { if case .map(let fields) = self { return fields[name] ?? .null }; return .null }
		set { if case .map(var fields) = self { fields[name] = newValue; self = .map(fields) } }
	}
	public var string: String {
		switch self {
		case .number(let value): NSDecimalNumber(decimal: value).stringValue
		case .text(let value): value
		case .flag(let value): String(value)
		default: ""
		}
	}
	public var items: [Wire] { if case .list(let rows) = self { return rows }; return [] }
	public var integer: Int? { Int(string) }
	public var enabled: Bool { self == .flag(true) }
	public static func int(_ id: Int) -> Wire { .number(Decimal(id)) }
}

public enum ProviderType: String, CaseIterable, Sendable {
	case indexer, downloadclient, importlist, notification, metadata
	public var title: String {
		switch self {
		case .indexer: "Indexers"
		case .downloadclient: "Download Clients"
		case .importlist: "Import Lists"
		case .notification: "Connect"
		case .metadata: "Metadata"
		}
	}
}

public struct Provider: Identifiable, Sendable, Equatable {
	public let id = UUID()
	public var resource: Wire
	public init(_ value: Wire) { resource = value }
	public var serverID: Int? { resource["id"].integer.flatMap { $0 > 0 ? $0 : nil } }
	public var title: String {
		for key in ["name", "implementationName", "implementation"] where !resource[key].string.isEmpty {
			return resource[key].string
		}
		return "Provider"
	}
	public var fields: [Wire] {
		resource["fields"].items.sorted { ($0["order"].integer ?? 0) < ($1["order"].integer ?? 0) }
	}
	public func value(_ key: String) -> Wire { fields.first { $0["name"].string == key }?["value"] ?? .null }
	public mutating func set(_ key: String, _ value: Wire) {
		var rows = resource["fields"].items
		guard let index = rows.firstIndex(where: { $0["name"].string == key }) else { return }
		rows[index]["value"] = value
		resource["fields"] = .list(rows)
	}
	public static func sensitive(_ field: Wire) -> Bool {
		let name = field["name"].string.lowercased()
		let sensitive = ["password", "apikey", "token", "secret", "passkey", "cookie", "credential"]
		return !["", "normal", "0"].contains(field["privacy"].string.lowercased())
			|| ["password", "oauth"].contains(field["type"].string.lowercased()) || sensitive.contains(where: name.contains)
			|| field["value"].string == "********"
	}
	public var duplicate: Provider {
		var draft = Provider(resource)
		draft.resource["id"] = .int(0)
		draft.resource["name"] = .text(title + " copy")
		for field in fields where Self.sensitive(field) || field["hidden"].string == "hidden" {
			draft.set(field["name"].string, .null)
		}
		return draft
	}
}

public struct ProviderTest: Decodable, Sendable, Identifiable {
	public let id: Int
	public let isValid: Bool?
	public let validationFailures: [FailureKey]?
	public struct FailureKey: Decodable, Sendable { public let propertyName: String? }
	public var passed: Bool { isValid ?? (validationFailures?.isEmpty == true) }
}

extension Client {
	public func providers(_ type: ProviderType, templates: Bool = false) async throws -> [Provider] {
		let result: [Wire] = try await get(type.rawValue + (templates ? "/schema" : ""))
		return result.flatMap { row in [Provider(row)] + (templates ? row["presets"].items.map(Provider.init) : []) }
	}
	public enum ProviderOperation: Sendable { case save, test, delete }
	public func submitProvider(_ provider: Provider, type: ProviderType, operation: ProviderOperation) async throws {
		let path = type.rawValue
		let id = provider.serverID
		if operation == .delete {
			guard let id else { throw Failure.invalidResponse }
			_ = try await fetch(path + "/\(id)", method: "DELETE")
			return
		}
		let route = operation == .test ? "/test" : id.map { "/\($0)" } ?? ""
		let method = operation == .save && id != nil ? "PUT" : "POST"
		do {
			_ = try await fetch(path + route, method: method, body: JSONEncoder().encode(provider.resource))
		} catch Failure.validation(let errors) {
			throw Failure.validation(
				errors.map {
					var issue = $0; issue.errorMessage = nil; return issue
				})
		}
	}
	public func testProviders(_ type: ProviderType) async throws -> [ProviderTest] {
		let data = try await fetch(type.rawValue + "/testall", method: "POST")
		return try JSONDecoder().decode([ProviderTest].self, from: data)
	}
	public func providerOptions(_ provider: Provider, type: ProviderType, action: String) async throws -> [Wire] {
		guard !action.isEmpty, action.allSatisfy({ $0.isLetter || $0.isNumber }),
			provider.fields.contains(where: { $0["selectOptionsProviderAction"].string == action })
		else { throw Failure.path }
		let bytes = try await fetch(
			type.rawValue + "/action/" + action, method: "POST", body: JSONEncoder().encode(provider.resource))
		let result = try JSONDecoder().decode(Wire.self, from: bytes)
		return result["options"].items
	}
}
