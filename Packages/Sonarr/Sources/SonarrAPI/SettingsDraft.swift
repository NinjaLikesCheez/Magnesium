import CoreFoundation
import Foundation

public enum ServerConfig: String, Sendable {
	case host, ui, importlist, downloadclient, indexer, naming, media = "mediamanagement"
}

public enum ConfigError: Error { case outdated, unconfirmed }

public struct SettingsDraft: Sendable {
	public let section: ServerConfig
	private let original: Data
	private let start: [String: String]
	public var values: [String: String]
	public var changed: [String] { values.keys.filter { values[$0] != start[$0] }.sorted() }
	public init(section: ServerConfig, resource: Data) throws {
		guard let fields = try JSONSerialization.jsonObject(with: resource) as? [String: Any],
			fields["id"] as? Int == 1
		else { throw Failure.invalidResponse }
		self.section = section
		original = resource
		start = fields.compactMapValues { value -> String? in
			if let text = value as? String { return text }
			guard let number = value as? NSNumber else { return nil }
			if CFGetTypeID(number) == CFBooleanGetTypeID() { return String(number.boolValue) }
			return number.stringValue
		}
		values = start
		if section == .host { values["apiKey"] = nil }
	}
	public func merged(with fresh: SettingsDraft) throws -> Data {
		guard section == fresh.section,
			var current = try JSONSerialization.jsonObject(with: fresh.original) as? [String: Any]
		else { throw Failure.invalidResponse }
		if section == .media {
			let minimum = "minimumFreeSpaceWhenImporting"
			if changed.contains(minimum), (Int(values[minimum] ?? "") ?? 0) < 100 {
				throw Failure.invalidResponse
			}
			if values["useScriptImport"] == "true", values["scriptImportPath"]?.isEmpty != false {
				throw Failure.invalidResponse
			}
		}
		for key in changed {
			guard section != .host || key != "apiKey" else { throw ConfigError.outdated }
			guard start[key] == fresh.start[key] else { throw ConfigError.outdated }
			guard let value = values[key] else { throw Failure.invalidResponse }
			if current[key] is String {
				current[key] = value
			} else if let number = current[key] as? NSNumber {
				if CFGetTypeID(number) == CFBooleanGetTypeID() {
					guard let flag = Bool(value) else { throw Failure.invalidResponse }
					current[key] = flag
				} else {
					guard let integer = Int(value), integer >= 0 else { throw Failure.invalidResponse }
					current[key] = integer
				}
			} else {
				throw Failure.invalidResponse
			}
		}
		return try JSONSerialization.data(withJSONObject: current)
	}
}

extension Client {
	public func settings(_ section: ServerConfig) async throws -> SettingsDraft {
		try SettingsDraft(section: section, resource: await fetch("config/" + section.rawValue))
	}
	public func saveSettings(_ draft: SettingsDraft) async throws -> SettingsDraft {
		let current = try await settings(draft.section)
		guard !draft.changed.isEmpty else { return current }
		let body = try draft.merged(with: current)
		do {
			_ = try await fetch("config/" + draft.section.rawValue + "/1", method: "PUT", body: body)
		} catch Failure.validation(let issues) { throw Failure.validation(issues) } catch { throw ConfigError.unconfirmed }
		guard let saved = try? await settings(draft.section),
			draft.changed.allSatisfy({ saved.values[$0] == draft.values[$0] })
		else { throw ConfigError.unconfirmed }
		return saved
	}
}

extension Client {
	public func namingExamples(_ draft: SettingsDraft) async throws -> [String: String] {
		guard draft.section == .naming else { throw Failure.invalidResponse }
		let query = draft.values.keys.sorted().map { URLQueryItem(name: $0, value: draft.values[$0]) }
		let samples: [String: String?] = try await get("config/naming/examples", query: query)
		return samples.compactMapValues { $0 }
	}
}
