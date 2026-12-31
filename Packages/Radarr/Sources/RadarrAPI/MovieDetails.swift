import Foundation

extension RadarrClient {
	public func movie(_ id: Int) async throws -> MovieDetails {
		try validateMovieID(id)
		let result: MovieDetails = try await get("movie/\(id)")
		guard result.summary.id == id, result.metadata.movieFile?.movieId ?? id == id else {
			throw RadarrError.invalidResponse
		}
		return result
	}

	public func credits(_ id: Int) async throws -> [MovieCredit] {
		try await get("credit", query: movieQuery(id))
	}

	public func movieFiles(_ id: Int) async throws -> [MovieFile] {
		let files: [MovieFile] = try await get("moviefile", query: movieQuery(id))
		guard files.allSatisfy({ $0.movieId == id }) else { throw RadarrError.invalidResponse }
		return files
	}

	public func extraFiles(_ id: Int) async throws -> [MovieExtra] {
		let extras: [MovieExtra] = try await get("extrafile", query: movieQuery(id))
		guard extras.allSatisfy({ $0.movieId == id }) else { throw RadarrError.invalidResponse }
		return extras
	}

	func movieQuery(_ id: Int) throws -> [URLQueryItem] {
		try validateMovieID(id)
		return [URLQueryItem(name: "movieId", value: String(id))]
	}

	private func validateMovieID(_ id: Int) throws {
		guard id > 0, Int32(exactly: id) != nil else { throw RadarrError.invalidURL }
	}
}

/// Decode the additional fields only for the selected movie, not the entire library.
public struct MovieDetails: Decodable, Sendable {
	public struct Collection: Decodable, Sendable {
		public let title: String?
		public let tmdbId: Int?
	}

	public struct Ratings: Decodable, Sendable {
		public struct Rating: Decodable, Sendable {
			public let value: Double?
			public let votes: Int?
		}
		public let imdb, tmdb, metacritic, rottenTomatoes, trakt: Rating?
	}

	public struct Metadata: Decodable, Sendable {
		package let path, rootFolderPath: String?
		package let tags: [Int]?
		let addOptions: OriginalAddOptions?
		public let overview, certification: String?
		public let runtime: Int?
		public let inCinemas, digitalRelease, physicalRelease, releaseDate, physicalReleaseNote: String?
		public let collection: Collection?
		public let ratings: Ratings?
		public fileprivate(set) var movieFile: MovieFile?
	}

	public let summary: MovieSummary
	public let metadata: Metadata

	/// MovieEditorController skips format calculation, but can return a rename or correction for the same file.
	init(editor: MovieDetails, fresh: MovieDetails) {
		summary = editor.summary
		var metadata = editor.metadata
		if let id = editor.summary.movieFileId, id > 0, id == fresh.summary.movieFileId,
			editor.summary.hasFile != false, let file = fresh.metadata.movieFile {
			metadata.movieFile?.customFormats = file.customFormats
			metadata.movieFile?.customFormatScore = file.customFormatScore
		}
		self.metadata = metadata
	}

	public init(from decoder: any Decoder) throws {
		summary = try MovieSummary(from: decoder)
		metadata = try Metadata(from: decoder)
	}
}

public struct MovieCredit: Decodable, Sendable {
	public let personName, type, character, department, job: String?
	public let order: Int?
}

public struct MovieExtra: Decodable, Sendable {
	public let movieId: Int
	public let relativePath, title, type: String?
	public let languageTags: [String]?
}

public struct MovieFile: Decodable, Sendable {
	public struct Named: Decodable, Equatable, Sendable {
		public let name: String?
	}

	public struct MediaInfo: Decodable, Sendable {
		public struct Audio: Decodable, Sendable {
			public let language, codec, profile: String?
			public let channels: Double?
		}
		public struct Subtitle: Decodable, Sendable {
			public let language, format, title: String?
		}
		public let resolution, videoCodec, videoDynamicRange, videoDynamicRangeType, runTime: String?
		public let videoBitDepth: Int?
		public let videoFps, audioChannels: Double?
		public let audioCodec, audioLanguages, subtitles: String?
		public let audioStreams: [Audio]?
		public let subtitleStreams: [Subtitle]?
	}

	public let movieId: Int?
	package let id: Int?
	public let relativePath, path, edition: String?
	public let size: Int64?
	package let dateAdded: String?
	package let indexerFlags: Int?
	public let quality: ReleaseResult.QualityModel?
	public let languages: [ReleaseResult.Language]?
	public fileprivate(set) var customFormats: [Named]?
	public fileprivate(set) var customFormatScore: Int?
	public let mediaInfo: MediaInfo?
}
