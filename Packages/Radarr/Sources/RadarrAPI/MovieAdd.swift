import Foundation

package enum MovieMonitor: String, CaseIterable, Sendable, Encodable {
	case movieOnly, movieAndCollection, none
}

package struct MovieAddChoices: Sendable {
	package struct Profile: Identifiable, Decodable, Hashable, Sendable {
		package let id: Int
		package let name: String
	}
	package struct Tag: Identifiable, Decodable, Hashable, Sendable {
		package let id: Int
		package let label: String
	}
	package let profiles: [Profile]
	package let tags: [Tag]
}

func validID(_ value: Int) -> Bool { value > 0 && Int32(exactly: value) != nil }

extension LookupMovie {
	package var hasCollection: Bool { validID(collection?.tmdbId ?? 0) }
}

package struct MovieAddOptions: Sendable {
	let availability: MovieAvailability
	let monitor: MovieMonitor
	let searchForMovie: Bool

	package init(availability: MovieAvailability, monitor: MovieMonitor, searchForMovie: Bool) {
		self.availability = availability
		self.monitor = monitor
		self.searchForMovie = searchForMovie
	}
}

// Only copy lookup identity and metadata, not library IDs, paths or inherited policy.
private struct MovieAddResource: Encodable, Sendable {
	let tmdbId: Int
	let title, originalTitle, imdbId, titleSlug: String?
	let year: Int?
	let rootFolderPath: String
	let qualityProfileId: Int
	let tags: [Int]
	let monitored: Bool
	let minimumAvailability: MovieAvailability
	struct AddOptions: Encodable, Sendable {
		let monitor: MovieMonitor
		let searchForMovie: Bool
	}
	let addOptions: AddOptions
}

extension RadarrClient {
	package func movieProfiles() async throws -> [MovieAddChoices.Profile] {
		let profiles: [MovieAddChoices.Profile] = try await get("qualityprofile")
		guard Set(profiles.map(\.id)).count == profiles.count,
			profiles.allSatisfy({ validID($0.id) && $0.name.contains { !$0.isWhitespace } })
		else { throw RadarrError.invalidResponse }
		return profiles
	}

	package func movieAddChoices() async throws -> MovieAddChoices {
		async let profiles = movieProfiles()
		async let tags: [MovieAddChoices.Tag] = get("tag")
		let choices = try await MovieAddChoices(profiles: profiles, tags: tags)
		guard Set(choices.tags.map(\.id)).count == choices.tags.count,
			choices.tags.allSatisfy({ validID($0.id) && $0.label.contains { !$0.isWhitespace } })
		else { throw RadarrError.invalidResponse }
		return choices
	}

	package func addMovie(
		_ movie: LookupMovie, root: RootFolder, profile: Int, tags: Set<Int>, options: MovieAddOptions
	) async throws -> MovieSummary {
		guard validID(movie.tmdbId), validID(root.id), root.accessible, !root.path.utf8.contains(0),
			root.path.contains(where: { !$0.isWhitespace }), validID(profile), tags.allSatisfy(validID),
			options.monitor != .movieAndCollection || movie.hasCollection
		else { throw RadarrError.validation }
		let body = MovieAddResource(
			tmdbId: movie.tmdbId, title: movie.title, originalTitle: movie.originalTitle, imdbId: movie.imdbId,
			titleSlug: movie.titleSlug, year: movie.year, rootFolderPath: root.path, qualityProfileId: profile,
			tags: tags.sorted(), monitored: options.monitor != .none, minimumAvailability: options.availability,
			addOptions: .init(monitor: options.monitor, searchForMovie: options.searchForMovie))
		do {
			let saved: MovieSummary = try await post("movie", body: body, expectedStatus: 201)
			guard validID(saved.id), saved.tmdbId == movie.tmdbId else { throw RadarrWriteError.uncertain }
			return saved
		} catch RadarrError.http(404) {
			// The controller may fail to resolve the created resource after inserting it.
			throw RadarrWriteError.uncertain
		}
	}
}
