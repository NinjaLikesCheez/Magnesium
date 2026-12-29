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
		let data: Data =
			switch section {
			case .host: try await bytes(.getConfigHost())
			case .ui: try await bytes(.getConfigUI())
			case .importlist: try await bytes(.getConfigImportList())
			case .downloadclient: try await bytes(.getConfigDownloadClient())
			case .indexer: try await bytes(.getConfigIndexer())
			case .naming: try await bytes(.getConfigNaming())
			case .media: try await bytes(.getConfigMediaManagement())
			}
		return try SettingsDraft(section: section, resource: data)
	}
	public func saveSettings(_ draft: SettingsDraft) async throws -> SettingsDraft {
		let current = try await settings(draft.section)
		guard !draft.changed.isEmpty else { return current }
		let body = try draft.merged(with: current)
		do {
			switch draft.section {
			case .host: _ = try await bytes(.putConfigHostById(id: 1), preserving: body)
			case .ui: _ = try await bytes(.putConfigUIById(id: 1), preserving: body)
			case .importlist: _ = try await bytes(.putConfigImportListById(id: 1), preserving: body)
			case .downloadclient: _ = try await bytes(.putConfigDownloadClientById(id: 1), preserving: body)
			case .indexer: _ = try await bytes(.putConfigIndexerById(id: 1), preserving: body)
			case .naming: _ = try await bytes(.putConfigNamingById(id: 1), preserving: body)
			case .media: _ = try await bytes(.putConfigMediaManagementById(id: 1), preserving: body)
			}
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
		let values = draft.values
		let samples: [String: String?] = try await decode(
			.getConfigNamingExamples(
				renameEpisodes: values["renameEpisodes"].flatMap(Bool.init),
				replaceIllegalCharacters: values["replaceIllegalCharacters"].flatMap(Bool.init),
				colonReplacementFormat: values["colonReplacementFormat"].flatMap(Int.init),
				customColonReplacementFormat: values["customColonReplacementFormat"],
				multiEpisodeStyle: values["multiEpisodeStyle"].flatMap(Int.init),
				standardEpisodeFormat: values["standardEpisodeFormat"], dailyEpisodeFormat: values["dailyEpisodeFormat"],
				animeEpisodeFormat: values["animeEpisodeFormat"], seriesFolderFormat: values["seriesFolderFormat"],
				seasonFolderFormat: values["seasonFolderFormat"], specialsFolderFormat: values["specialsFolderFormat"],
				id: values["id"].flatMap(Int.init), resourceName: values["resourceName"]))
		return samples.compactMapValues { $0 }
	}
}
