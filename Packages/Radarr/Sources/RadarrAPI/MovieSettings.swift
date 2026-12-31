import Foundation

// Movie.ApplyChanges also replaces these options on a single-movie PUT.
struct OriginalAddOptions: Codable, Sendable {
	let ignoreEpisodesWithFiles, ignoreEpisodesWithoutFiles, searchForMovie: Bool?
	let monitor, addMethod: String?
}

package struct MovieSettings: Sendable {
	package struct Draft: Equatable, Sendable {
		package var profile: Int
		package var tags: Set<Int>
		package var availability: MovieAvailability
		package var root: Int?
		package var move = false
		package var monitored: Bool?
	}

	package struct Review: Sendable {
		package let original: MovieSettings
		package let draft: Draft
		package let path: String
		package var id: Int { original.movie.summary.id }
		package var changesPath: Bool { path != original.path }
	}

	package let movie: MovieDetails
	package let path: String
	package let choices: MovieAddChoices
	package let roots: [RootFolder]
	package let draft: Draft
	private let folder: String

	init(movie: MovieDetails, choices: MovieAddChoices, roots: [RootFolder], folder: String) throws {
		let summary = movie.summary
		guard let path = movie.metadata.path, !path.isEmpty, summary.monitored != nil,
			let tmdb = summary.tmdbId, validID(tmdb), let profile = summary.qualityProfileId,
			choices.profiles.contains(where: { $0.id == profile }), let tags = movie.metadata.tags,
			Set(tags).isSubset(of: choices.tags.map(\.id)),
			let availability = summary.minimumAvailability.flatMap(MovieAvailability.init(rawValue:))
		else { throw RadarrError.validation }
		self.movie = movie
		self.path = path
		self.choices = choices
		self.roots = roots
		self.folder = folder
		draft = Draft(profile: profile, tags: Set(tags), availability: availability)
	}

	package func destination(_ rootID: Int?) -> String? {
		guard let rootID else { return path }
		guard let root = roots.first(where: { $0.id == rootID && $0.accessible }),
			folder != ".", folder != "..", !folder.isEmpty, !folder.hasSuffix("."),
			folder == folder.trimmingCharacters(in: .whitespacesAndNewlines),
			folder.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil,
			root.path.validServerFolder, path.validServerFolder
		else { return nil }
		let separator = root.path.contains("\\") ? "\\" : "/"
		let target = root.path + (root.path.hasSuffix(separator) ? "" : separator) + folder
		guard target.serverKey != path.serverKey || target.utf8.elementsEqual(path.utf8) else { return nil }
		return target
	}

	package func review(_ proposed: Draft) -> Review? {
		guard let target = destination(proposed.root), choices.profiles.contains(where: { $0.id == proposed.profile }),
			proposed.tags.isSubset(of: choices.tags.map(\.id)) else { return nil }
		var normalized = proposed
		if target == path {
			normalized.root = nil
			normalized.move = false
		}
		guard normalized != draft else { return nil }
		return Review(original: self, draft: normalized, path: target)
	}
}

extension String {
	var validServerFolder: Bool {
		let parts = split { $0 == "/" || $0 == "\\" }
		guard !parts.contains("."), !parts.contains(".."), rangeOfCharacter(from: .controlCharacters) == nil
		else { return false }
		return hasPrefix("/") || hasPrefix("\\\\") || (first?.isLetter == true && dropFirst().hasPrefix(":\\"))
	}

	// Conservative collision key only. Never send a locally normalized path to the server.
	var serverKey: String { split(whereSeparator: { $0 == "/" || $0 == "\\" }).joined(separator: "/").lowercased() }

	func overlapsFolder(_ other: String) -> Bool {
		let lhs = serverKey
		let rhs = other.serverKey
		return lhs == rhs || lhs.hasPrefix(rhs + "/") || rhs.hasPrefix(lhs + "/")
	}
}

extension RadarrClient {
	package func movieSettings(_ id: Int) async throws -> MovieSettings {
		struct Folder: Decodable { let folder: String }
		let current = try await movie(id)
		async let choices = movieAddChoices()
		async let roots = rootFolders()
		async let folder: Folder = get("movie/\(id)/folder")
		return try await MovieSettings(movie: current, choices: choices, roots: roots, folder: folder.folder)
	}

	private struct Update: Encodable {
		let id: Int
		let qualityProfileId: Int
		let minimumAvailability: MovieAvailability
		let monitored: Bool?
		let tags: [Int]
		let path: String
		let rootFolderPath: String?
		let addOptions: OriginalAddOptions?
	}

	package func saveSettings(_ review: MovieSettings.Review) async throws {
		let original = review.original
		let proposed = review.draft
		let fresh = try await movieSettings(review.id)
		guard fresh.path.utf8.elementsEqual(original.path.utf8), fresh.draft == original.draft,
			fresh.movie.summary.tmdbId == original.movie.summary.tmdbId,
			fresh.movie.summary.movieFileId == original.movie.summary.movieFileId,
			fresh.review(proposed)?.path.utf8.elementsEqual(review.path.utf8) == true,
			Set(fresh.choices.profiles) == Set(original.choices.profiles),
			Set(fresh.choices.tags) == Set(original.choices.tags)
		else { throw MovieEditConflict(current: fresh.movie) }
		if review.changesPath { try await validateDestination(review, fresh: fresh) }
		// Re-read after the potentially slow library and disk checks. Preserve unrelated
		// monitoring and add options from this last read, not the opened editor.
		let current = try await movie(review.id)
		guard current.summary.tmdbId == fresh.movie.summary.tmdbId,
			current.summary.movieFileId == fresh.movie.summary.movieFileId, current.summary.monitored != nil,
			current.summary.qualityProfileId == fresh.draft.profile,
			current.summary.minimumAvailability == fresh.draft.availability.rawValue,
			current.metadata.tags.map({ Set($0) }) == fresh.draft.tags,
			current.metadata.path?.utf8.elementsEqual(fresh.path.utf8) == true
		else { throw MovieEditConflict(current: current) }
		let root = fresh.roots.first { $0.id == proposed.root }
		let body = Update(
			id: review.id, qualityProfileId: proposed.profile, minimumAvailability: proposed.availability,
			monitored: current.summary.monitored, tags: proposed.tags.sorted(), path: review.path,
			rootFolderPath: root?.path ?? current.metadata.rootFolderPath, addOptions: current.metadata.addOptions)
		do {
			let reply: MovieSummary = try await put(
				"movie/\(review.id)", query: [.init(name: "moveFiles", value: String(proposed.move))],
				body: body, expectedStatus: 202)
			guard reply.id == review.id else { throw RadarrWriteError.uncertain }
		} catch RadarrError.http(404) {
			// The controller queues the move before resolving the response resource.
			throw RadarrWriteError.uncertain
		}
	}
}
