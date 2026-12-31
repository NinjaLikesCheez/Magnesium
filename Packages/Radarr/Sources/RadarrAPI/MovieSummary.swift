import Foundation

extension RadarrClient {
	public func movies() async throws -> [MovieSummary] {
		let movies: [MovieSummary] = try await get("movie")
		try validateMovieIDs(movies)
		return movies
	}

	func validateMovieIDs(_ movies: [MovieSummary]) throws {
		var ids = Set<Int>()
		for movie in movies {
			guard movie.id > 0, Int32(exactly: movie.id) != nil, ids.insert(movie.id).inserted else {
				throw RadarrError.invalidResponse
			}
		}
	}
}

/// MovieController embeds alternate titles and file details in the unpaged library response.
public struct MovieSummary: Identifiable, Decodable, Sendable {
	public struct Alias: Decodable, Sendable {
		public let title: String?
	}

	public struct QualityModel: Decodable, Sendable {
		public struct Quality: Decodable, Sendable {
			public let name: String?
		}
		public let quality: Quality?
	}

	public struct File: Decodable, Sendable {
		public let size: Int64?
		public let quality: QualityModel?
	}

	private struct Cover: Decodable, Sendable {
		let coverType: String?
		let url: String?
	}

	public let id: Int
	public let tmdbId: Int?
	package let path: String?
	public let title: String?
	public let originalTitle: String?
	public let alternateTitles: [Alias]?
	public let year: Int?
	public let status: String?
	public let minimumAvailability: String?
	public let monitored: Bool?
	public let qualityProfileId: Int?
	public let isAvailable: Bool?
	public let hasFile: Bool?
	public let movieFileId: Int?
	public let movieFile: File?
	public let sizeOnDisk: Int64?
	private let images: [Cover]?

	var deletionFolder: DeletionFolder? { DeletionFolder(path) }
	package var hasRemovalPath: Bool { deletionFolder != nil }

	/// Compare the server folder without exposing it in presentation or diagnostics.
	package func matchesRemovalTarget(_ other: Self) -> Bool {
		id == other.id && tmdbId == other.tmdbId && title == other.title && year == other.year
			&& path.map { Data($0.utf8) } == other.path.map { Data($0.utf8) }
			&& movieFileId == other.movieFileId && hasFile == other.hasFile
			&& movieFile?.size == other.movieFile?.size
	}

	/// Only retain Radarr's short cache token in the cache key, never a URL or arbitrary query.
	public var posterRevision: String? { revision("poster") }
	public var fanartRevision: String? { revision("fanart") }

	private func revision(_ kind: String) -> String? {
		guard let url = images?.first(where: { $0.coverType == kind })?.url,
			let components = URLComponents(string: url), let query = components.query
		else { return nil }
		// Early Radarr 6 emits canonical decimal DateTime.Ticks, at most 19 digits (never a 20-byte hash).
		let prefix = "lastWrite="
		if let raw = components.percentEncodedQuery, raw.hasPrefix(prefix) {
			let value = raw.dropFirst(prefix.count)
			guard value.utf8.count <= 19, let ticks = UInt64(value), ticks <= 3_155_378_975_999_999_999,
				String(ticks) == value
			else { return nil }
			return String(value)
		}
		guard query.hasPrefix("h=") else { return nil }
		let token = query.dropFirst(2)
		guard token.utf8.count == 20, token.allSatisfy(\.isHexDigit) else { return nil }
		return String(token)
	}
}
