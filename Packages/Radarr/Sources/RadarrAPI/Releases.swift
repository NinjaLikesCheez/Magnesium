import Foundation

public enum ReleaseScope: Hashable, Sendable {
	case movie(Int)
	case rss
}

extension RadarrClient {
	public func releases(_ scope: ReleaseScope) async throws -> [ReleaseResult] {
		let query: [URLQueryItem] = switch scope {
		case .movie(let id): try movieQuery(id)
		case .rss: []
		}
		let rows: [ReleaseRow] = try await get("release", query: query)
		var seen = Set<ReleaseResult.ID>()
		// Preserve Radarr's priority order if an indexer repeats a report.
		return rows.compactMap { row in
			guard let result = row.result, seen.insert(result.id).inserted else { return nil }
			return result
		}
	}
}

// Skip unidentified rows without inventing a cache key or suppressing other decoding errors.
private struct ReleaseRow: Decodable, Sendable {
	private enum CodingKeys: String, CodingKey { case guid }
	let result: ReleaseResult?

	init(from decoder: Decoder) throws {
		let fields = try decoder.container(keyedBy: CodingKeys.self)
		guard let guid = try fields.decodeIfPresent(String.self, forKey: .guid),
			!guid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		else {
			result = nil
			return
		}
		result = try ReleaseResult(from: decoder)
	}
}

public struct ReleaseResult: Identifiable, Decodable, Sendable, CustomStringConvertible {
	/// ReleaseController keys its cache by indexer and GUID. GUIDs can contain private URLs.
	public struct Identity: Hashable, Sendable, CustomStringConvertible {
		fileprivate let indexer: Int
		fileprivate let guid: String
		public var description: String { "ReleaseResult.ID(redacted)" }
	}

	fileprivate let guid: String
	public let indexerId: Int
	public var id: Identity { Identity(indexer: indexerId, guid: guid) }
	static func historyIdentity(indexer: String?, guid: String?) -> Identity? {
		guard let indexer, let number = Int(indexer), let guid else { return nil }
		return Identity(indexer: number, guid: guid)
	}
	public var description: String { "ReleaseResult(redacted)" }
	public let title, indexer, releaseGroup, `protocol`: String?
	public let mappedMovieId: Int?
	public let quality: MovieSummary.QualityModel?
	public let size: Int64?
	public let age: Int?
	public let ageHours, ageMinutes: Double?
	public let seeders, leechers: Int?
	public let languages, customFormats: [MovieFile.Named]?
	public let customFormatScore: Int?
	// The tagged GET mapper emits the flag names directly, not the numeric POST bitmask.
	public let indexerFlags, rejections: [String]?
	public let approved, temporarilyRejected, rejected: Bool?
}
