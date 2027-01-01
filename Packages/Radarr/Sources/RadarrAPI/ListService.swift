import Foundation

package enum ListService: String, Sendable {
	case importlist, metadata

	package var setting: String { self == .metadata ? "certificationCountry" : "listSyncLevel" }
	package var options: [String] {
		self == .metadata
			? ["au", "br", "ca", "fr", "de", "gb", "in", "ie", "it", "nz", "ro", "es", "us"]
			: ["disabled", "logOnly", "keepAndUnmonitor", "removeAndKeep", "removeAndDelete"]
	}
}

package struct ListServiceDestination: Equatable, Sendable {
	let id: Int
	let path: String
	let profile: Int
	let tags: Set<Int>

	package static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.id == rhs.id && lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.profile == rhs.profile && lhs.tags == rhs.tags
	}
}

package struct ListServiceOptions: Sendable {
	package let roots: [RootFolder]
	package let choices: MovieAddChoices

	package func destination(_ row: ProviderResource) -> ListServiceDestination? {
		guard case .integer(let profile) = row["qualityProfileId"], choices.profiles.contains(where: { $0.id == profile }),
			case .text(let path) = row["rootFolderPath"],
			let root = roots.first(where: { $0.path.utf8.elementsEqual(path.utf8) }),
			root.accessible, case .list(let values) = row["tags"] else { return nil }
		let tags = Set(choices.tags.filter { values.contains(.integer($0.id)) }.map(\.id))
		guard tags.count == values.count else { return nil }
		return ListServiceDestination(id: root.id, path: path, profile: profile, tags: tags)
	}
}

extension ProviderResource {
	// Only values may change within the server's schema. Opaque settings (including
	// header arrays) cannot be safely edited or treated as fresh credentials.
	package func allowsServiceDraft(_ draft: Self) -> Bool {
		guard fields.count == draft.fields.count else { return false }
		var expected = self
		var retained = false
		var connectionChanged = false
		for (field, edited) in zip(fields, draft.fields) {
			let name = field["name"].string
			let key = name.lowercased().filter(\.isLetter)
			let old = field["value"]
			let new = edited["value"]
			if new == .text("********"), id == 0 || old != new { return false }
			if old == new {
				if field.retainsServiceSecret(key: key) { retained = true }
				continue
			}
			if case .object = old { return false }
			if case .list = old, field.retainsServiceSecret(key: key) { return false }
			if field["type"].string.lowercased() == "keyvaluelist" { return false }
			let credentials = ["password", "apikey", "token", "accesstoken", "refreshtoken", "secret",
				"passkey", "authkey", "username"]
			if !credentials.contains(key) { connectionChanged = true }
			expected.set(name, new)
		}
		guard !retained || !connectionChanged else { return false }
		for key in ["name", "enable", "enabled", "enableAuto", "monitor", "minimumAvailability", "searchOnAdd",
			"qualityProfileId", "rootFolderPath", "tags"] where self[key] != draft[key] {
			expected[key] = draft[key]
		}
		return (try? expected.sameService(as: draft)) == true
	}

	// Swift String equality ignores some byte-level changes in paths and field values.
	func sameService(as other: Self) throws -> Bool {
		let encoder = JSONEncoder()
		encoder.outputFormatting = .sortedKeys
		return try encoder.encode(self) == encoder.encode(other)
	}

	func confirms(_ draft: Self, kind: ListService) -> Bool {
		let keys = kind == .metadata ? ["enable"] : [
			"enabled", "enableAuto", "monitor", "minimumAvailability", "searchOnAdd", "qualityProfileId", "rootFolderPath",
		]
		guard ["name", "implementation", "configContract"].allSatisfy({ self[$0] == draft[$0] }),
			keys.allSatisfy({ self[$0] == draft[$0] }),
			self["rootFolderPath"].string.utf8.elementsEqual(draft["rootFolderPath"].string.utf8),
			self["tags"].items.map(\.string).sorted() == draft["tags"].items.map(\.string).sorted() else { return false }
		return draft.fields.allSatisfy { field in
			guard let saved = fields.first(where: { $0["name"] == field["name"] }) else { return false }
			return saved["value"] == field["value"] || saved["value"] == .text("********")
		}
	}
}

private extension FilterValue {
	func retainsServiceSecret(key: String) -> Bool {
		let value = self["value"]
		guard value != .null, value != .text(""), value != .list([]) else { return false }
		let kind = self["type"].string.lowercased()
		let privateKeys = ["password", "key", "token", "secret", "cookie", "credential", "auth", "header", "username"]
		if ![.null, .integer(0), .text("normal")].contains(self["privacy"])
			|| ["password", "oauth", "keyvaluelist"].contains(kind) || privateKeys.contains(where: key.contains)
			|| value == .text("********") { return true }
		switch value {
		case .object: return true
		case .list(let items):
			if kind == "tag" {
				return !items.allSatisfy { if case .text(let tag) = $0 { return tag != "********" }; return false }
			}
			let options = self["selectOptions"].items.map { $0["value"] }
			return !["select", "tagselect", "device"].contains(kind) || !items.allSatisfy { item in
				switch item {
				case .integer, .number, .flag, .text: item != .text("********") && options.contains(item)
				default: false
				}
			}
		case .text(let text):
			if ["url", "baseurl", "host"].contains(key), let parts = URLComponents(string: text) {
				return parts.user != nil || parts.password != nil || parts.query != nil || parts.fragment != nil
					|| text.contains("@") || (parts.path.contains("/") && parts.path != "/")
			}
			return !["select", "tagselect", "device"].contains(kind)
				|| !self["selectOptions"].items.contains { $0["value"] == value }
		default: return false
		}
	}
}

extension RadarrClient {
	package func listOptions() async throws -> ListServiceOptions {
		async let choices = movieAddChoices()
		let roots = try await rootFolders()
		guard Set(roots.map(\.path)).count == roots.count else { throw RadarrError.invalidResponse }
		return try await ListServiceOptions(roots: roots, choices: choices)
	}

	package func services(_ kind: ListService, templates: Bool = false) async throws -> [ProviderResource] {
		let rows: [ProviderResource] = try await get(kind.rawValue + (templates ? "/schema" : ""))
		if templates {
			guard rows.allSatisfy({ $0["id"] == .null || $0["id"] == .integer(0) }) else { throw RadarrError.invalidResponse }
		} else if !rows.allSatisfy({ validID($0.id) }) || Set(rows.map(\.id)).count != rows.count {
			throw RadarrError.invalidResponse
		}
		return rows
	}

	private func validateService(
		_ kind: ListService, original: ProviderResource, draft: ProviderResource, destination: ListServiceDestination?
	) async throws {
		guard original.allowsServiceDraft(draft), draft.name.contains(where: { !$0.isWhitespace })
		else { throw RadarrError.validation }
		let rows = try await services(kind, templates: original.id == 0)
		guard try rows.contains(where: { try $0.sameService(as: original) }) else { throw RadarrError.validation }
		if kind == .importlist {
			guard let destination, try await listOptions().destination(draft) == destination,
				MovieAvailability(rawValue: draft["minimumAvailability"].string) != nil,
				MovieMonitor(rawValue: draft["monitor"].string) != nil else { throw RadarrError.validation }
		}
	}

	package func testService(
		_ kind: ListService, original: ProviderResource, draft: ProviderResource, destination: ListServiceDestination?
	) async throws {
		try await validateService(kind, original: original, draft: draft, destination: destination)
		try await testProviderResource(draft, route: kind.rawValue)
	}

	package func saveService(
		_ kind: ListService, original: ProviderResource, draft: ProviderResource, destination: ListServiceDestination?
	) async throws {
		try await validateService(kind, original: original, draft: draft, destination: destination)
		let reply: ProviderResource
		do {
			if original.id == 0 {
				reply = try await post(kind.rawValue, body: draft, expectedStatus: 201)
			} else {
				reply = try await put("\(kind.rawValue)/\(original.id)", body: draft, expectedStatus: 202)
			}
		} catch RadarrError.http(404) { throw RadarrWriteError.uncertain }
		guard validID(reply.id), original.id == 0 || reply.id == original.id,
			let rows = try? await services(kind), let saved = rows.first(where: { $0.id == reply.id }),
			saved.confirms(draft, kind: kind) else { throw RadarrWriteError.uncertain }
	}

	package func removeService(_ kind: ListService, original: ProviderResource) async throws {
		guard validID(original.id), let current = try await services(kind).first(where: { $0.id == original.id }),
			try current.sameService(as: original) else { throw RadarrError.validation }
		try await delete("\(kind.rawValue)/\(original.id)", expectedStatus: 200)
		guard let rows = try? await services(kind), !rows.contains(where: { $0.id == original.id }) else {
			throw RadarrWriteError.uncertain
		}
	}
}
