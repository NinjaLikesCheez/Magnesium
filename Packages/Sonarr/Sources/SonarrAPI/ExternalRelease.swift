import Foundation

public struct ParsedRelease: Decodable, Sendable {
	public struct Info: Decodable, Sendable {
		public let seriesTitle: String?
		public let quality: EpisodeFile.Quality?
	}
	public let parsedEpisodeInfo: Info?
	public let series: Series?
	public let episodes: [Episode]?
}

public enum PushResult: String, Sendable {
	case approved = "Approved", pending = "Pending", rejected = "Rejected"
}

public struct ExternalRelease: Sendable {
	public var title = ""
	public var path = ""
	public var link = ""
	public var torrent = true
	public var published = Date()
	public var indexer: Int?
	public var client: Int?
	public init() {}
	public var canParse: Bool {
		let input = title + path
		return !(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
			&& HistoryEvent.safe(input) == input && !input.contains("?")
	}
	public var valid: Bool {
		guard canParse, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			let url = URLComponents(string: link), url.user == nil, url.password == nil, !link.contains(where: \.isWhitespace)
		else { return false }
		switch url.scheme?.lowercased() {
		case "http", "https": return url.host?.isEmpty == false
		case "magnet":
			return torrent && url.queryItems?.contains { $0.name == "xt" && $0.value?.hasPrefix("urn:") == true } == true
		default: return false
		}
	}
}

extension Client {
	public func parseRelease(_ draft: ExternalRelease) async throws -> ParsedRelease {
		guard draft.canParse else { throw Failure.invalidResponse }
		var query: Query = [.init(name: "title", value: draft.title.isEmpty ? draft.path : draft.title)]
		if !draft.path.isEmpty { query.append(.init(name: "path", value: draft.path)) }
		return try await get("parse", query: query)
	}
	public func pushRelease(_ draft: ExternalRelease) async throws -> PushResult {
		guard draft.valid else { throw Failure.invalidResponse }
		var fields: [String: Any] = [
			"title": draft.title, "protocol": draft.torrent ? "torrent" : "usenet",
			"publishDate": draft.published.ISO8601Format(),
		]
		fields[draft.link.lowercased().hasPrefix("magnet:") ? "magnetUrl" : "downloadUrl"] = draft.link
		fields["indexerId"] = draft.indexer
		fields["downloadClientId"] = draft.client
		struct Decision: Decodable { let approved, temporarilyRejected, rejected: Bool? }
		do {
			let data = try await fetch("release/push", method: "POST", body: JSONSerialization.data(withJSONObject: fields))
			let rows = try JSONDecoder().decode([Decision].self, from: data)
			guard rows.count == 1, let row = rows.first else { throw Failure.invalidResponse }
			if row.temporarilyRejected == true { return .pending }
			if row.rejected == true { return .rejected }
			guard row.approved == true else { throw Failure.invalidResponse }
			return .approved
		} catch Failure.validation { throw Failure.validation([]) } catch { throw Failure.invalidResponse }
	}
}
