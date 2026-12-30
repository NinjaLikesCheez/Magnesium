import Foundation

/// Explicit scopes keep numeric titles and punctuation out of the ID parser.
public struct MovieLookupQuery: Sendable, Equatable {
	public enum Scope: Sendable, CaseIterable { case title, tmdb, imdb }
	public let scope: Scope
	fileprivate let value: String

	public init?(_ scope: Scope, _ text: String) {
		let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !term.isEmpty else { return nil }
		self.scope = scope
		switch scope {
		case .title:
			value = term
		case .tmdb:
			guard term.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int32(term), number > 0 else { return nil }
			value = String(number)
		case .imdb:
			let digits = term.dropFirst(2)
			guard term.lowercased().hasPrefix("tt"), (7...8).contains(digits.count),
				digits.utf8.allSatisfy({ (48...57).contains($0) }), digits.contains(where: { $0 != "0" })
			else { return nil }
			value = term.lowercased()
		}
	}
}

/// Lookup resources may have no Radarr ID. Only a fresh library match establishes membership.
public struct LookupMovie: Decodable, Hashable, Sendable, Identifiable {
	public struct Cover: Decodable, Hashable, Sendable {
		public let coverType, url, remoteUrl: String?
	}

	public struct Collection: Decodable, Hashable, Sendable {
		public let title: String?
		public let tmdbId: Int?
	}

	public var id: Int { tmdbId }
	public let tmdbId: Int
	public let imdbId, title, originalTitle, titleSlug, overview, certification: String?
	public let year, runtime: Int?
	public let images: [Cover]?
	public let remotePoster: String?
	public let collection: Collection?
}

extension RadarrClient {
	public func lookupMovies(_ query: MovieLookupQuery) async throws -> [LookupMovie] {
		let movies: [LookupMovie]
		switch query.scope {
		case .title:
			movies = try await get("movie/lookup", query: [URLQueryItem(name: "term", value: query.value)])
		case .tmdb, .imdb:
			let key = query.scope == .tmdb ? "tmdb" : "imdb"
			let movie: LookupMovie
			do {
				movie = try await get("movie/lookup/\(key)", query: [URLQueryItem(name: "\(key)Id", value: query.value)])
			} catch RadarrError.http(404) {
				return []
			}
			let identity = query.scope == .tmdb ? String(movie.tmdbId) : movie.imdbId?.lowercased()
			guard identity == query.value else { throw RadarrError.invalidResponse }
			movies = [movie]
		}
		var seen = Set<Int>()
		return try movies.filter { movie in
			guard movie.tmdbId > 0, Int32(exactly: movie.tmdbId) != nil else { throw RadarrError.invalidResponse }
			return seen.insert(movie.tmdbId).inserted
		}
	}

	/// The filtered movie endpoint returns zero or one resource. Never infer absence from an error.
	public func libraryMovie(tmdbId: Int) async throws -> MovieSummary? {
		guard tmdbId > 0, Int32(exactly: tmdbId) != nil else { throw RadarrError.validation }
		let matches: [MovieSummary] = try await get("movie", query: [URLQueryItem(name: "tmdbId", value: String(tmdbId))])
		guard let movie = matches.first else { return nil }
		guard matches.count == 1, movie.tmdbId == tmdbId, movie.id > 0, Int32(exactly: movie.id) != nil else {
			throw RadarrError.invalidResponse
		}
		return movie
	}
}
