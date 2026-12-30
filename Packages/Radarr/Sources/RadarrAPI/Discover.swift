import Foundation

package struct DiscoverMovie: Decodable, Identifiable, Sendable {
	package var id: Int { movie.tmdbId }
	package let movie: LookupMovie
	package private(set) var lists: Set<Int>
	package private(set) var recommended, trending, popular, existing, excluded: Bool

	private enum CodingKeys: CodingKey {
		case lists, isRecommendation, isTrending, isPopular, isExisting, isExcluded
	}

	package init(from decoder: any Decoder) throws {
		movie = try LookupMovie(from: decoder)
		let fields = try decoder.container(keyedBy: CodingKeys.self)
		lists = try fields.decodeIfPresent(Set<Int>.self, forKey: .lists) ?? []
		recommended = try fields.decodeIfPresent(Bool.self, forKey: .isRecommendation) ?? false
		trending = try fields.decodeIfPresent(Bool.self, forKey: .isTrending) ?? false
		popular = try fields.decodeIfPresent(Bool.self, forKey: .isPopular) ?? false
		existing = try fields.decodeIfPresent(Bool.self, forKey: .isExisting) ?? false
		excluded = try fields.decodeIfPresent(Bool.self, forKey: .isExcluded) ?? false
		guard validID(id), lists.allSatisfy(validID) else { throw RadarrError.invalidResponse }
	}

	fileprivate mutating func merge(_ other: Self) {
		lists.formUnion(other.lists)
		recommended = recommended || other.recommended
		trending = trending || other.trending
		popular = popular || other.popular
		existing = existing || other.existing
		excluded = excluded || other.excluded
	}
}

private struct Exclusion: Decodable, Sendable {
	let id, tmdbId: Int
}

private struct NewExclusion: Encodable, Sendable {
	let tmdbId: Int
	let movieTitle: String
	let movieYear: Int
}

extension RadarrClient {
	/// The controller always includes enabled lists, even without the three optional feeds.
	package func discoverMovies() async throws -> [DiscoverMovie] {
		let flags = ["includeRecommendations", "includeTrending", "includePopular"]
		let rows: [DiscoverMovie] = try await get(
			"importlist/movie", query: flags.map { URLQueryItem(name: $0, value: "true") })
		var indices: [Int: Int] = [:]
		var picks: [DiscoverMovie] = []
		for row in rows {
			if let index = indices[row.id] {
				picks[index].merge(row)
			} else {
				indices[row.id] = picks.count
				picks.append(row)
			}
		}
		return picks
	}

	/// A title can leave the recommendation feed without being excluded. Check the actual list.
	package func excludedMovieIDs() async throws -> Set<Int> {
		var ids = Set<Int>()
		var total: Int?
		var number = 1
		repeat {
			let result: RadarrPage<Exclusion> = try await page("exclusions/paged", page: number, pageSize: 250)
			guard result.page == number, result.pageSize > 0, result.totalRecords >= 0,
				total == nil || total == result.totalRecords,
				result.records.count == min(result.pageSize, result.totalRecords - ids.count)
			else { throw RadarrError.invalidResponse }
			for record in result.records {
				guard validID(record.id), validID(record.tmdbId), ids.insert(record.tmdbId).inserted else {
					throw RadarrError.invalidResponse
				}
			}
			total = result.totalRecords
			number += 1
		} while ids.count != total
		return ids
	}

	package func excludeMovie(_ movie: LookupMovie) async throws {
		let year = movie.year ?? 0
		guard validID(movie.id), let title = movie.title, title.contains(where: { !$0.isWhitespace }),
			year >= 0, Int32(exactly: year) != nil else { throw RadarrError.validation }
		let body = NewExclusion(tmdbId: movie.id, movieTitle: title, movieYear: year)
		do {
			let saved: Exclusion = try await post("exclusions", body: body, expectedStatus: 201)
			guard validID(saved.id), saved.tmdbId == movie.id else { throw RadarrWriteError.uncertain }
		} catch RadarrError.http(404) {
			// RestPostById can fail to retrieve an already inserted exclusion.
			throw RadarrWriteError.uncertain
		}
	}
}
