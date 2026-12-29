import Foundation

extension QueueEntry {
	public var pending: Bool { status == "delay" || status == "downloadClientUnavailable" }
	public func sameRelease(_ other: Self) -> Bool {
		id == other.id && title == other.title && downloadId == other.downloadId && episodeId == other.episodeId
			&& seriesId == other.seriesId && pending == other.pending
	}
}

public struct QueueChange: Sendable {
	public enum Removal: String, Sendable { case ignore, remove, category }
	public enum Block: String, Sendable { case none, only, replace }
	public var method = Removal.ignore
	public var block = Block.none
	public init() {}
	public var query: Client.Query {
		[
			.init(name: "removeFromClient", value: String(method == .remove)),
			.init(name: "changeCategory", value: String(method == .category)),
			.init(name: "blocklist", value: String(block != .none)),
			.init(name: "skipRedownload", value: String(block == .only)),
		]
	}
	public func valid(_ rows: [QueueEntry]) -> Bool {
		guard !rows.isEmpty else { return false }
		if block == .replace && rows.contains(where: { $0.pending }) { return false }
		if method == .category { return rows.allSatisfy { !$0.pending && $0.downloadClientHasPostImportCategory == true } }
		if method == .ignore { return rows.allSatisfy { $0.pending || $0.seriesId != nil } }
		return true
	}
}

extension Client {
	public func queueSnapshot() async throws -> [QueueEntry] {
		try await get(
			"queue/details",
			query: [.init(name: "includeSeries", value: "true"), .init(name: "includeEpisode", value: "true")])
	}
	public func applyQueue(_ rows: [QueueEntry], removal: QueueChange?) async throws {
		guard let first = rows.first, !rows.isEmpty else { throw Failure.invalidResponse }
		if let removal {
			guard removal.valid(rows) else { throw Failure.invalidResponse }
		} else if !rows.allSatisfy({ $0.pending }) {
			throw Failure.invalidResponse
		}
		let ids = Set(rows.map(\.id)).sorted()
		let path = (removal == nil ? "queue/grab/" : "queue/") + (ids.count == 1 ? String(first.id) : "bulk")
		let body = ids.count == 1 ? nil : try JSONEncoder().encode(["ids": ids])
		_ = try await fetch(path, query: removal?.query ?? [], method: removal == nil ? "POST" : "DELETE", body: body)
	}
}
