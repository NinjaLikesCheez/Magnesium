/// Only the three choices offered by Radarr's AvailabilitySelectInput, not every movie status.
package enum MovieAvailability: String, CaseIterable, Sendable, Encodable {
	case announced, inCinemas, released
}

package struct MovieEditConflict: Error, CustomStringConvertible, CustomDebugStringConvertible {
	package let current: MovieDetails
	package var description: String { "MovieEditConflict(redacted)" }
	package var debugDescription: String { description }
}

package enum MovieMonitoringChange: Sendable {
	case monitored(Bool)
	case availability(from: MovieAvailability, to: MovieAvailability)

	package func matches(_ movie: MovieSummary) -> Bool {
		switch self {
		case .monitored(let value): movie.monitored == value
		case .availability(_, let value): movie.minimumAvailability == value.rawValue
		}
	}
}

extension RadarrClient {
	/// MovieEditorController applies only supplied fields to the latest server record.
	/// Unlike PUT movie/{id}, it doesn't need a round trip of paths, tags or add options.
	private struct Edit: Encodable, Sendable {
		let movieIds: [Int]
		var monitored: Bool?
		var minimumAvailability: MovieAvailability?
	}

	package func updateMovie(_ id: Int, change: MovieMonitoringChange) async throws -> MovieDetails {
		let fresh = try await movie(id)
		if change.matches(fresh.summary) { return fresh }
		var edit = Edit(movieIds: [id])
		switch change {
		case .monitored(let value):
			guard fresh.summary.monitored != nil else { throw RadarrError.invalidResponse }
			edit.monitored = value
		case .availability(let original, let value):
			guard fresh.summary.minimumAvailability == original.rawValue else { throw MovieEditConflict(current: fresh) }
			edit.minimumAvailability = value
		}
		let records: [MovieDetails] = try await put("movie/editor", body: edit)
		guard records.count == 1, let result = records.first, result.summary.id == id,
			result.metadata.movieFile?.movieId ?? id == id, change.matches(result.summary)
		else { throw RadarrWriteError.uncertain }
		return MovieDetails(editor: result, fresh: fresh)
	}
}
