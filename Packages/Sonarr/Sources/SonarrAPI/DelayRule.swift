import Foundation

public struct DelayRule: Codable, Identifiable, Equatable, Sendable {
	public var id: Int?
	public var order = 0
	public var enableTorrent = true
	public var enableUsenet = true
	public var preferredProtocol = "usenet"
	public var usenetDelay = 0
	public var torrentDelay = 0
	public var bypassIfHighestQuality = false
	public var bypassIfAboveCustomFormatScore = false
	public var minimumCustomFormatScore = 0
	public var tags = Set<Int>()
	public init() {}
	public var fallback: Bool { id == 1 }
	public func problem(in rows: [Self]) -> String? {
		if !enableTorrent && !enableUsenet { return "Enable at least one protocol." }
		if usenetDelay < 0 || torrentDelay < 0 { return "Delays cannot be negative." }
		if !["torrent", "usenet"].contains(preferredProtocol) { return "Choose the preferred protocol." }
		if preferredProtocol == "torrent" ? !enableTorrent : !enableUsenet { return "Choose an enabled protocol." }
		if fallback != tags.isEmpty { return "Only the fallback can be untagged." }
		if rows.contains(where: { $0.id != id && !$0.tags.isDisjoint(with: tags) }) {
			return "A tag already has a delay profile."
		}
		return nil
	}
}

extension Client {
	public func delayRules() async throws -> [DelayRule] {
		let result: [DelayRule] = try await get("delayprofile")
		return result.sorted { $0.order < $1.order }
	}
	public func saveDelay(_ draft: DelayRule, original: DelayRule, delete: Bool) async throws {
		let current = try await delayRules()
		guard original.id == draft.id, original.id == nil || current.contains(original) else { throw ConfigError.outdated }
		if delete {
			guard let id = draft.id, id > 1 else { throw Failure.invalidResponse }
			_ = try await fetch("delayprofile/\(id)", method: "DELETE")
		} else {
			guard draft.problem(in: current) == nil else { throw Failure.invalidResponse }
			let path = draft.id.map { "delayprofile/\($0)" } ?? "delayprofile"
			_ = try await fetch(path, method: draft.id == nil ? "POST" : "PUT", body: JSONEncoder().encode(draft))
		}
	}
	public func reorderDelay(_ id: Int, after: Int?) async throws {
		guard id > 1, after != id, after != 1 else { throw Failure.invalidResponse }
		let query: Query = after.map { [URLQueryItem(name: "after", value: String($0))] } ?? []
		_ = try await fetch("delayprofile/reorder/\(id)", query: query, method: "PUT")
	}
}
