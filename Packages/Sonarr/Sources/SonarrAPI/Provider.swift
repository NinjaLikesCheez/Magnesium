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

private extension Wire {
	// Canonically equivalent strings can route to different paths on the receiving server.
	func matchesDestination(_ other: Wire) -> Bool {
		switch (self, other) {
		case let (.text(left), .text(right)):
			return left.utf8.elementsEqual(right.utf8)
		case let (.list(left), .list(right)):
			return left.elementsEqual(right) { $0.matchesDestination($1) }
		case let (.map(left), .map(right)):
			return left.count == right.count && left.allSatisfy { key, value in
				guard let index = right.index(forKey: key) else { return false }
				return key.utf8.elementsEqual(right[index].key.utf8) && value.matchesDestination(right[index].value)
			}
		default: return self == other
		}
	}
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
	private let savedHeaderDestination: [Wire]?
	public init(_ value: Wire) {
		resource = value
		let rows = value["fields"].items
		let hasHeaders = rows.contains { field in
			Self.isHeaderField(field) && ![Wire.null, .list([]), .map([:]), .text("")].contains(field["value"])
		}
		savedHeaderDestination = (value["id"].integer ?? 0) > 0 && hasHeaders ? Self.destination(rows) : nil
	}
	public static func isHeaderField(_ field: Wire) -> Bool {
		field["type"].string.lowercased() == "keyvaluelist" || field["name"].string.lowercased().contains("header")
	}
	private static func destination(_ rows: [Wire]) -> [Wire] {
		rows.filter { field in
			let name = field["name"].string.lowercased()
			return field["type"].string.lowercased() == "url" || name.contains("url")
				|| ["host", "port", "usessl", "scheme", "endpoint", "path", "proxy"].contains(name)
		}
	}
	public var changedHeaderDestination: Bool {
		guard let savedHeaderDestination else { return false }
		let current = Self.destination(resource["fields"].items)
		return !current.elementsEqual(savedHeaderDestination, by: { $0.matchesDestination($1) })
	}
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
		return isHeaderField(field) || !["", "normal", "0"].contains(field["privacy"].string.lowercased())
			|| ["password", "oauth"].contains(field["type"].string.lowercased()) || sensitive.contains(where: name.contains)
			|| field["value"].string == "********"
	}
	public var duplicate: Provider {
		var copy = resource
		copy["id"] = .int(0)
		copy["name"] = .text(title + " copy")
		var rows = resource["fields"].items
		for index in rows.indices where Self.sensitive(rows[index]) || rows[index]["hidden"].string == "hidden" {
			rows[index]["value"] = .null
		}
		if !rows.isEmpty { copy["fields"] = .list(rows) }
		return Provider(copy)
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
		let result: [Wire] =
			switch type {
			case .indexer: try await decode(templates ? .getIndexerSchema() : .getIndexer())
			case .downloadclient: try await decode(templates ? .getDownloadClientSchema() : .getDownloadClient())
			case .importlist: try await decode(templates ? .getImportListSchema() : .getImportList())
			case .notification: try await decode(templates ? .getNotificationSchema() : .getNotification())
			case .metadata: try await decode(templates ? .getMetadataSchema() : .getMetadata())
			}
		return result.flatMap { row in [Provider(row)] + (templates ? row["presets"].items.map(Provider.init) : []) }
	}
	public enum ProviderOperation: Sendable { case save, test, delete }
	public func submitProvider(_ provider: Provider, type: ProviderType, operation: ProviderOperation) async throws {
		let id = provider.serverID
		if operation == .delete {
			guard let id else { throw Failure.invalidResponse }
			switch type {
			case .indexer: _ = try await send(.deleteIndexerById(id: id))
			case .downloadclient: _ = try await send(.deleteDownloadClientById(id: id))
			case .importlist: _ = try await send(.deleteImportListById(id: id))
			case .notification: _ = try await send(.deleteNotificationById(id: id))
			case .metadata: _ = try await send(.deleteMetadataById(id: id))
			}
			return
		}
		guard !provider.changedHeaderDestination else { throw Failure.validation([]) }
		let data = try JSONEncoder().encode(provider.resource)
		do {
			if operation == .test {
				switch type {
				case .indexer: _ = try await bytes(.postIndexerTest(), preserving: data)
				case .downloadclient: _ = try await bytes(.postDownloadClientTest(), preserving: data)
				case .importlist: _ = try await bytes(.postImportListTest(), preserving: data)
				case .notification: _ = try await bytes(.postNotificationTest(), preserving: data)
				case .metadata: _ = try await bytes(.postMetadataTest(), preserving: data)
				}
			} else {
				switch type {
				case .indexer: try await saveResource(data, id: id, create: .postIndexer(), update: { .putIndexerById(id: $0) })
				case .downloadclient:
					try await saveResource(
						data, id: id, create: .postDownloadClient(), update: { .putDownloadClientById(id: $0) })
				case .importlist:
					try await saveResource(data, id: id, create: .postImportList(), update: { .putImportListById(id: $0) })
				case .notification:
					try await saveResource(data, id: id, create: .postNotification(), update: { .putNotificationById(id: $0) })
				case .metadata:
					try await saveResource(data, id: id, create: .postMetadata(), update: { .putMetadataById(id: $0) })
				}
			}
		} catch Failure.validation(let errors) {
			throw Failure.validation(
				errors.map {
					var issue = $0; issue.errorMessage = nil; return issue
				})
		}
	}
	public func testProviders(_ type: ProviderType) async throws -> [ProviderTest] {
		let endpoint: SonarrEndpoint<Never, Data> =
			switch type {
			case .indexer: .postIndexerTestAll()
			case .downloadclient: .postDownloadClientTestAll()
			case .importlist: .postImportListTestAll()
			case .notification: .postNotificationTestAll()
			case .metadata: .postMetadataTestAll()
			}
		let data = try await send(endpoint)
		return try JSONDecoder().decode([ProviderTest].self, from: data)
	}
	public func providerOptions(_ provider: Provider, type: ProviderType, action: String) async throws -> [Wire] {
		guard !provider.changedHeaderDestination else { throw Failure.validation([]) }
		guard !action.isEmpty, action.allSatisfy({ $0.isLetter || $0.isNumber }),
			provider.fields.contains(where: { $0["selectOptionsProviderAction"].string == action })
		else { throw Failure.path }
		let data = try JSONEncoder().encode(provider.resource)
		let bytes: Data =
			switch type {
			case .indexer: try await self.bytes(.postIndexerActionByName(name: action), preserving: data)
			case .downloadclient: try await self.bytes(.postDownloadClientActionByName(name: action), preserving: data)
			case .importlist: try await self.bytes(.postImportListActionByName(name: action), preserving: data)
			case .notification: try await self.bytes(.postNotificationActionByName(name: action), preserving: data)
			case .metadata: try await self.bytes(.postMetadataActionByName(name: action), preserving: data)
			}
		let result = try JSONDecoder().decode(Wire.self, from: bytes)
		return result["options"].items
	}
}
