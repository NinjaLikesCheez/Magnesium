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
		let result: [DelayRule] = try await decode(.getDelayProfile())
		return result.sorted { $0.order < $1.order }
	}
	public func saveDelay(_ draft: DelayRule, original: DelayRule, delete: Bool) async throws {
		let current = try await delayRules()
		guard original.id == draft.id, original.id == nil || current.contains(original) else { throw ConfigError.outdated }
		if delete {
			guard let id = draft.id, id > 1 else { throw Failure.invalidResponse }
			_ = try await bytes(.deleteDelayProfileById(id: id))
			return
		}
		guard draft.problem(in: current) == nil,
			let preferred = SonarrV3.DownloadProtocol(rawValue: draft.preferredProtocol)
		else { throw Failure.invalidResponse }
		let body = try SonarrV3.DelayProfileResource(
			id: draft.id.map(SonarrV3.integer), enableUsenet: draft.enableUsenet, enableTorrent: draft.enableTorrent,
			preferredProtocol: preferred, usenetDelay: SonarrV3.integer(draft.usenetDelay),
			torrentDelay: SonarrV3.integer(draft.torrentDelay), bypassIfHighestQuality: draft.bypassIfHighestQuality,
			bypassIfAboveCustomFormatScore: draft.bypassIfAboveCustomFormatScore,
			minimumCustomFormatScore: SonarrV3.integer(draft.minimumCustomFormatScore),
			order: SonarrV3.integer(draft.order), tags: Set(draft.tags.map(SonarrV3.integer)))
		if let id = draft.id {
			_ = try await bytes(.putDelayProfileById(id: id), body: body)
		} else {
			_ = try await bytes(.postDelayProfile(), body: body)
		}
	}
	public func reorderDelay(_ id: Int, after: Int?) async throws {
		guard id > 1, after != id, after != 1 else { throw Failure.invalidResponse }
		_ = try await bytes(.putDelayProfileReorderById(id: id, after: after))
	}
}
