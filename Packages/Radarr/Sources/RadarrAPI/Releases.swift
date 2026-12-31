import Foundation

public enum ReleaseScope: Hashable, Sendable {
	case movie(Int)
	case rss
}

extension RadarrClient {
	private struct Grab: Codable, Sendable {
		let guid: String
		let indexerId, movieId: Int
		let shouldOverride: Bool?
		let quality: ReleaseResult.QualityModel?
		let languages: [ReleaseResult.Language]?
	}

	public func grab(_ report: ReleaseResult, movieID: Int) async throws {
		guard report.canTarget(movieID) else { throw RadarrError.validation }
		// A missing match needs only movieId. Replacing an existing one requires all three fields.
		let correct = report.mappedMovieId != nil && report.mappedMovieId != movieID
		let body = Grab(
			guid: report.guid, indexerId: report.indexerId, movieId: movieID, shouldOverride: correct ? true : nil,
			quality: correct ? report.quality : nil, languages: correct ? report.languages : nil)
		let echo: Grab = try await post("release", body: body, expectedStatus: 200)
		guard echo.guid == body.guid, echo.indexerId == body.indexerId, echo.movieId == movieID,
			(echo.shouldOverride == true) == correct else { throw RadarrWriteError.uncertain }
	}

	public func releases(_ scope: ReleaseScope) async throws -> [ReleaseResult] {
		let query: [URLQueryItem] = switch scope {
		case .movie(let id): try movieQuery(id)
		case .rss: []
		}
		let rows: [ReleaseRow] = try await get("release", query: query)
		// Radarr caches the last report per key. A POST echo cannot prove which movie it used.
		// Keep priority order only when the movie match and review decision agree for the entire key.
		var firstIndex: [ReleaseResult.ID: Int] = [:]
		var conflicts = Set<ReleaseResult.ID>()
		var reports: [ReleaseResult] = []
		for report in rows.compactMap(\.result) {
			if let index = firstIndex[report.id] {
				let first = reports[index]
				if first.mappedMovieId != report.mappedMovieId || first.approved != report.approved
					|| first.rejected != report.rejected || first.temporarilyRejected != report.temporarilyRejected
					|| first.rejections != report.rejections || first.downloadAllowed != report.downloadAllowed {
					conflicts.insert(report.id)
				}
			} else {
				firstIndex[report.id] = reports.count
				reports.append(report)
			}
		}
		return reports.filter { !conflicts.contains($0.id) }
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
	public struct QualityModel: Codable, Sendable, Hashable {
		public struct Quality: Codable, Sendable, Hashable {
			package let id: Int?
			let resolution: Int?
			let source, modifier: String?
			public let name: String?
		}
		struct Revision: Codable, Sendable, Hashable {
			let version, real: Int?
			let isRepack: Bool?
		}
		public let quality: Quality?
		let revision: Revision?
	}
	public struct Language: Codable, Sendable, Hashable {
		package let id: Int?
		public let name: String?
	}
	public let quality: QualityModel?
	public let size: Int64?
	public let age: Int?
	public let ageHours, ageMinutes: Double?
	public let seeders, leechers: Int?
	public let languages: [Language]?
	public let customFormats: [MovieFile.Named]?
	public let customFormatScore: Int?
	// The tagged GET mapper emits the flag names directly, not the numeric POST bitmask.
	public let indexerFlags, rejections: [String]?
	public let approved, temporarilyRejected, rejected: Bool?
	public let downloadAllowed: Bool?

	public func canTarget(_ movieID: Int) -> Bool {
		let valid = 1...Int(Int32.max)
		guard valid.contains(indexerId), valid.contains(movieID),
			!guid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
		guard let mappedMovieId, movieID != mappedMovieId else { return true }
		guard let qualityID = quality?.quality?.id, valid.contains(qualityID),
			let languages, !languages.isEmpty else { return false }
		return languages.allSatisfy { valid.contains($0.id ?? 0) }
	}
}
