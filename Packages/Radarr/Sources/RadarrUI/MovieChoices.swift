import Foundation
import RadarrAPI

extension MovieSummary {
	var displayTitle: String {
		if let title, !title.isEmpty { return title }
		if let originalTitle, !originalTitle.isEmpty { return originalTitle }
		return "Untitled Movie"
	}

	var releaseYear: Int? { year.flatMap { $0 > 0 ? $0 : nil } }

	var filePresent: Bool? {
		if let hasFile { return hasFile }
		if movieFile != nil { return true }
		return movieFileId.map { $0 > 0 }
	}

	var fileSize: Int64? {
		guard filePresent != false, let bytes = movieFile?.size ?? sizeOnDisk, bytes > 0 else { return nil }
		return bytes
	}
}

struct MovieChoices: Codable, Equatable, Sendable {
	enum Order: String, Codable { case title, year, size }
	enum Filter: String, Codable, CaseIterable {
		case all, monitored, unmonitored, available, upcoming, missing, downloaded

		var label: String {
			switch self {
			case .all: "All Movies"
			case .upcoming: "Not Yet Available"
			case .downloaded: "On Disk"
			default: rawValue.capitalized
			}
		}
	}

	var order = Order.title
	var filter = Filter.all
	var posters = true

	@MainActor static func key(_ id: UUID) -> String {
		RadarrSession.preferenceKey("movies", installationID: id)
	}

	@concurrent func visible(
		_ movies: [MovieSummary], search: String, rules: [MovieRule]? = nil, unverifiedMovieIDs: Set<Int> = []
	) async throws -> [MovieSummary] {
		let predicates = rules?.compactMap(FilterDraft.Row.init(rule:))
		guard predicates?.count == rules?.count, predicates?.isEmpty != true else { throw RadarrError.validation }
		let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
		let matches = try movies.filter { movie in
			try Task.checkCancellation()
			guard predicates?.allSatisfy({ $0.matches(movie) }) ?? includes(movie, unverifiedMovieIDs: unverifiedMovieIDs)
			else { return false }
			return query.isEmpty || movie.title?.localizedStandardContains(query) == true
				|| movie.originalTitle?.localizedStandardContains(query) == true
				|| movie.alternateTitles?.contains { $0.title?.localizedStandardContains(query) == true } == true
		}
		func size(_ movie: MovieSummary) -> Int64 {
			unverifiedMovieIDs.contains(movie.id) ? 0 : (movie.fileSize ?? 0)
		}
		return try matches.sorted { lhs, rhs in
			try Task.checkCancellation()
			switch order {
			case .year where lhs.releaseYear != rhs.releaseYear: return (lhs.releaseYear ?? 0) > (rhs.releaseYear ?? 0)
			case .size where size(lhs) != size(rhs): return size(lhs) > size(rhs)
			default:
				let comparison = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
				return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
			}
		}
	}

	private func includes(_ movie: MovieSummary, unverifiedMovieIDs: Set<Int>) -> Bool {
		switch filter {
		case .all: true
		case .monitored: movie.monitored == true
		case .unmonitored: movie.monitored == false
		case .available: movie.isAvailable == true
		case .upcoming: movie.isAvailable == false
		case .missing: !unverifiedMovieIDs.contains(movie.id) && movie.filePresent == false
		case .downloaded: !unverifiedMovieIDs.contains(movie.id) && movie.filePresent == true
		}
	}
}
