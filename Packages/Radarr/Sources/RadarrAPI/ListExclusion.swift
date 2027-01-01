import Foundation

package struct ListExclusion: Codable, Equatable, Sendable {
	package let id: Int?
	package let tmdbId: Int
	package let movieTitle: String
	package let movieYear: Int

	var valid: Bool {
		validID(tmdbId) && movieTitle.contains { !$0.isWhitespace } && movieYear >= 0 && Int32(exactly: movieYear) != nil
	}
}

extension RadarrClient {
	package func listExclusions(page number: Int) async throws -> RadarrPage<ListExclusion> {
		let result: RadarrPage<ListExclusion> = try await page("exclusions/paged", page: number, pageSize: 50)
		guard result.page == number, result.pageSize == 50, result.totalRecords >= 0,
			result.records.count == min(50, result.totalRecords - (number - 1) * 50) else {
			throw RadarrError.invalidResponse
		}
		try validateExclusions(result.records)
		return result
	}

	private func validateExclusions(_ rows: [ListExclusion]) throws {
		guard rows.allSatisfy({ $0.valid && validID($0.id ?? 0) }),
			Set(rows.map(\.id)).count == rows.count, Set(rows.map(\.tmdbId)).count == rows.count else {
			throw RadarrError.invalidResponse
		}
	}

	package func resolveExclusions(_ input: String) async throws -> [ListExclusion] {
		let terms = input.split { $0 == "," || $0.isWhitespace }
		guard (1...25).contains(terms.count) else { throw RadarrError.validation }
		let excluded = try await excludedMovieIDs()
		var rows: [ListExclusion] = []
		for term in terms {
			guard let query = MovieLookupQuery(.tmdb, String(term)), let id = Int(term), !excluded.contains(id),
				!rows.contains(where: { $0.tmdbId == id }), let movie = try await lookupMovies(query).first,
				let title = movie.title else { throw RadarrError.validation }
			rows.append(ListExclusion(id: nil, tmdbId: id, movieTitle: title, movieYear: movie.year ?? 0))
		}
		return rows
	}

	package func allExclusions() async throws -> [ListExclusion] {
		let rows: [ListExclusion] = try await get("exclusions")
		try validateExclusions(rows)
		return rows
	}

	package func changeExclusions(_ rows: [ListExclusion], removing: Bool) async throws -> Set<Int> {
		let result = try await exclusionChangeResult(rows, removing: removing)
		guard let confirmed = result.confirmed else { throw RadarrWriteError.uncertain }
		return confirmed
	}

	package struct ExclusionChangeResult: Sendable {
		package let confirmed: Set<Int>?
		package let omitted: Set<Int>
	}

	package func exclusionChangeResult(_ rows: [ListExclusion], removing: Bool) async throws -> ExclusionChangeResult {
		var omitted = Set<Int>()
		let ids = Set(rows.map(\.tmdbId))
		guard !rows.isEmpty, ids.count == rows.count, rows.allSatisfy(\.valid) else { throw RadarrError.validation }
		let before = try await allExclusions()
		if removing {
			guard rows.allSatisfy(before.contains) else { throw RadarrError.validation }
			// The shared DELETE transport takes no body. Stop at the first unacknowledged removal.
			for row in rows {
				guard let id = row.id else { throw RadarrError.validation }
				do { try await delete("exclusions/\(id)", expectedStatus: 200) } catch { break }
			}
		} else {
			guard rows.allSatisfy({ $0.id == nil }), ids.isDisjoint(with: before.map(\.tmdbId)) else {
				throw RadarrError.validation
			}
			do {
				let saved: [ListExclusion] = try await post("exclusions/bulk", body: rows, expectedStatus: 200)
				// Only a valid subset of this submission identifies omissions. A lost or
				// contradictory reply leaves absent movies pending, even after readback.
				if !saved.isEmpty, (try? validateExclusions(saved)) != nil,
					saved.allSatisfy({ ids.contains($0.tmdbId) }),
					Set(saved.map(\.id)).isDisjoint(with: before.map(\.id)) {
					omitted = ids.subtracting(saved.map(\.tmdbId))
				}
			} catch is RadarrWriteError { /* Read back the full inventory even after a lost reply. */ }
		}
		guard let after = try? await allExclusions() else {
			return ExclusionChangeResult(confirmed: nil, omitted: omitted)
		}
		let remaining = Set(after.map(\.tmdbId))
		let confirmed = removing ? ids.subtracting(remaining) : ids.intersection(remaining)
		return ExclusionChangeResult(confirmed: confirmed, omitted: omitted.subtracting(confirmed))
	}
}
