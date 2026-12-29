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
		return try await decode(
			.getParse(title: draft.title.isEmpty ? draft.path : draft.title, path: draft.path.isEmpty ? nil : draft.path))
	}
	public func pushRelease(_ draft: ExternalRelease) async throws -> PushResult {
		guard draft.valid else { throw Failure.invalidResponse }
		let magnet = draft.link.lowercased().hasPrefix("magnet:")
		let body = try SonarrV3.ReleaseResource(
			indexerId: draft.indexer.map(SonarrV3.integer), title: draft.title, publishDate: draft.published,
			downloadUrl: magnet ? nil : draft.link, magnetUrl: magnet ? draft.link : nil,
			protocol: draft.torrent ? .torrent : .usenet, downloadClientId: draft.client.map(SonarrV3.integer))
		do {
			let rows = try await send(.postReleasePush(), body: body)
			guard rows.count == 1, let row = rows.first else { throw Failure.invalidResponse }
			if row.temporarilyRejected == true { return .pending }
			if row.rejected == true { return .rejected }
			guard row.approved == true else { throw Failure.invalidResponse }
			return .approved
		} catch Failure.validation { throw Failure.validation([]) } catch { throw Failure.invalidResponse }
	}
}
