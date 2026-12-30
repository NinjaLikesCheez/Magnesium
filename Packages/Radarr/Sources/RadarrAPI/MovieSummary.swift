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
	public let title: String?
	public let originalTitle: String?
	public let alternateTitles: [Alias]?
	public let year: Int?
	public let monitored: Bool?
	public let qualityProfileId: Int?
	public let isAvailable: Bool?
	public let hasFile: Bool?
	public let movieFileId: Int?
	public let movieFile: File?
	public let sizeOnDisk: Int64?
	private let images: [Cover]?

	/// Only retain Radarr's short cache token in the cache key, never a URL or arbitrary query.
	public var posterRevision: String? { revision("poster") }
	public var fanartRevision: String? { revision("fanart") }

	private func revision(_ kind: String) -> String? {
		guard let url = images?.first(where: { $0.coverType == kind })?.url,
			let query = URLComponents(string: url)?.query, query.hasPrefix("h=")
		else { return nil }
		let token = query.dropFirst(2)
		guard token.utf8.count == 20, token.allSatisfy(\.isHexDigit) else { return nil }
		return String(token)
	}
}
