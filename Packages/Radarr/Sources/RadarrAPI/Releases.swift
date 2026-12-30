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
		let rows: [ReleaseResult] = try await get("release", query: query)
		var seen = Set<ReleaseResult.ID>()
		// Preserve Radarr's priority order if an indexer repeats a report.
		return try rows.filter { row in
			guard !row.guid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
				throw RadarrError.invalidResponse
			}
			return seen.insert(row.id).inserted
		}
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
