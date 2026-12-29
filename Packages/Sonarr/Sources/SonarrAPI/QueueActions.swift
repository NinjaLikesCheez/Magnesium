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
		try await decode(.getQueueDetails(includeSeries: true, includeEpisode: true))
	}
	public func applyQueue(_ rows: [QueueEntry], removal: QueueChange?) async throws {
		let ids = Set(rows.map(\.id)).sorted()
		guard let first = ids.first else { throw Failure.invalidResponse }
		if let removal {
			guard removal.valid(rows) else { throw Failure.invalidResponse }
			let removeFromClient = removal.method == .remove
			let blocklist = removal.block != .none
			let skipRedownload = removal.block == .only
			let changeCategory = removal.method == .category
			if ids.count == 1 {
				_ = try await bytes(
					.deleteQueueById(
						id: first, removeFromClient: removeFromClient, blocklist: blocklist,
						skipRedownload: skipRedownload, changeCategory: changeCategory))
			} else {
				_ = try await bytes(
					.deleteQueueBulk(
						removeFromClient: removeFromClient, blocklist: blocklist, skipRedownload: skipRedownload,
						changeCategory: changeCategory),
					body: .init(ids: ids.map(SonarrV3.integer)))
			}
		} else {
			guard rows.allSatisfy({ $0.pending }) else { throw Failure.invalidResponse }
			if ids.count == 1 {
				_ = try await bytes(.postQueueGrabById(id: first))
			} else {
				_ = try await bytes(.postQueueGrabBulk(), body: .init(ids: ids.map(SonarrV3.integer)))
			}
		}
	}
}
