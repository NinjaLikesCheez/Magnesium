import Foundation

public struct FolderMatch: Identifiable, Sendable {
	public var id: String { path }
	public let path: String
	public let root: String
	public var term: String
	public var hits: [LookupHit] = []
	public var choice: LookupHit?
	public var override: AddPreferences?
	public var type: String?
	public init(folder: RemotePath, root: String) {
		path = folder.path; self.root = root; term = folder.name ?? folder.path
	}
	public func resource(_ defaults: AddPreferences, type: String) throws -> Wire {
		guard let choice else { throw ConfigError.outdated }
		var preferences = override ?? defaults
		preferences.missing = false; preferences.upgrades = false
		let request = AddRequest(hit: choice, options: preferences, type: self.type ?? type, root: root)
		var value = try JSONDecoder().decode(Wire.self, from: request.payload())
		value["path"] = .text(path)
		return value
	}
}
extension Client {
	public func importFolders(_ rows: [FolderMatch], defaults: AddPreferences, type: String) async throws {
		let selected = rows.filter { $0.choice != nil }
		let ids = Set(selected.compactMap { $0.choice?.id })
		let paths = Set(selected.map(\.path))
		let library = try await series()
		let available = try await roots().filter { $0.accessible != false }.flatMap { $0.unmappedFolders ?? [] }.map(\.path)
		guard !selected.isEmpty, ids.count == selected.count, paths.count == selected.count,
			ids.isDisjoint(with: library.compactMap(\.tvdbId)), paths.isDisjoint(with: library.compactMap(\.path)),
			selected.allSatisfy({ row in available.filter { $0 == row.path }.count == 1 })
		else { throw ConfigError.outdated }
		let body = try selected.map { try $0.resource(defaults, type: type) }
		_ = try await fetch("series/import", method: "POST", body: JSONEncoder().encode(body))
	}
}
